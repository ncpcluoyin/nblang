# -*- coding: utf-8 -*-
"""lower - 编译期名字解析 + AST → 降级语句（spec/09-lowering.md）。

产出是"平坦的 C 语句序列 + IR 注释序列"：

* 所有控制流都用 `goto L*`，所以生成出来的函数体是**平铺的**，没有嵌套
  花括号（09 §5 的模板就是这个形状）。局部变量名在函数内全局唯一，函数
  开头一次性声明 `t*` / `a*`（09 §8）。
* 作用域用 `cur` 指针 + `save*` 临时量显式进出，不依赖 C 的块作用域。
* 名字解析在编译期完成：`Sym` → `(depth, idx)`；找不到是编译错误
  `unbound: x`。一个块的绑定在**块入口**全部占好槽位（名字/冻结位是编译期
  静态表，运行期不再 nb_slot_def），所以同块前向引用是运行期
  `uninitialized`，不是 `unbound`（01 §3.4）。
* 09 §2（v3.36）的帧优化：没有绑定的块不建作用域；不逃逸（块体内不产生
  闭包）的作用域放 C 栈上，逃逸的才进 arena；字符串字面量是 static NbStr。
* 临时变量按 09 §4 的后序规则编号；09 §5 模板里的编号只是示意（见 README）。

本模块只做决定，不做排版；emit_c.py 负责按 09 §8 的格式拼出 C 文本。
"""

import re
from dataclasses import fields as dataclass_fields, is_dataclass

import messages
from parser import (Int, Float, Str, Null, Sym, Wild, Call, Index, Field,
                    Unary, Binary, Logical, Compare, Block, If, While, For,
                    Match, Lambda, Record, Array, BindFunc, BindValue,
                    BindField, BindFieldSet, BindDeref, BindDerefSet,
                    BindAlloc, BIND_FORMS, escape_bytes,
                    Import, Let, Var, Assign, Return, Break, Continue,
                    ExprStmt)
from util import INT_MIN, debug_float


# 带 <idx> 编号的绑定形式（07 §8：c_bind_value 不占号）。
_BIND_TYPES = BIND_FORMS


def _walk_nodes(value):
    """递归遍历 AST（dataclass/list），逐个产出节点。"""
    if is_dataclass(value):
        yield value
        for field_info in dataclass_fields(value):
            yield from _walk_nodes(getattr(value, field_info.name))
    elif isinstance(value, list):
        for item in value:
            yield from _walk_nodes(item)


def _index_bindings(stmts):
    """给模块内全部 c_bind_* 赋 <idx>：按源码位置（行、列）升序（07 §8）。"""
    nodes = [node for stmt in stmts for node in _walk_nodes(stmt)
             if isinstance(node, _BIND_TYPES)]
    nodes.sort(key=lambda node: (node.line, node.col))
    return {id(node): position for position, node in enumerate(nodes)}


class LowerError(Exception):
    """降级阶段错误：消息已记账，只用来中止。"""


# ---------------------------------------------------------------------------
# 名字、槽位、块
# ---------------------------------------------------------------------------
class Entry:
    __slots__ = ("name", "frozen", "idx", "getter")

    def __init__(self, name, frozen, idx=None, getter=None):
        self.name = name
        self.frozen = frozen
        self.idx = idx          # None = c_bind_value 动态读取，不占槽
        self.getter = getter


class Frame:
    __slots__ = ("entries", "table", "count")

    def __init__(self):
        self.entries = []
        self.table = {}
        self.count = 0          # 已分配的槽位数

    def declare(self, name, frozen, getter=None):
        """给本块登记一个绑定；返回 Entry。"""
        if getter is not None:
            entry = Entry(name, 1, idx=None, getter=getter)
        else:
            entry = Entry(name, frozen, idx=self.count)
            self.count += 1
        self.table[name] = entry
        self.entries.append(entry)
        return entry


# ---------------------------------------------------------------------------
# 表达式值：原子（内联）或临时变量
# ---------------------------------------------------------------------------
# 栈上作用域的槽位上限：超过就退回 arena，避免深递归把 C 栈吃掉。
_STACK_SCOPE_MAX = 64


class Atom:
    __slots__ = ("c", "ir")

    def __init__(self, c, ir):
        self.c = c
        self.ir = ir


class Temp:
    __slots__ = ("name",)

    def __init__(self, name):
        self.name = name


def c_of(value):
    return value.c if isinstance(value, Atom) else value.name


def ir_of(value):
    return value.ir if isinstance(value, Atom) else value.name


def mangle(module_name):
    """模块名 → C 标识符（09 §3）：`_` → `_U_`，再把 `/` 换成 `_S_`，单射。

    只把 `/` 换成 `__` 不是单射的：`a/b` 与 `a__b` 会撞成同一个全局符号。
    两条替换的先后顺序不能换：先编码 `_`，`/` 展开出来的 `_S_` 才不会被误伤。
    v3.30 的规范正文把替换写成 `_`→`_U`、`/`→`_S`，但同一段的例子是
    `a_b`→`a_U_b`、`std/core/array`→`std_S_core_S_array`；只有带尾部下划线
    （`_U_` / `_S_`）才对得上例子。实现按例子，报告里已登记这处正文笔误。
    """
    return module_name.replace("_", "_U_").replace("/", "_S_")


# ---------------------------------------------------------------------------
# 一个 C 函数的降级状态
# ---------------------------------------------------------------------------
class FnCtx:
    __slots__ = ("lowerer", "name", "lines", "ir", "temps", "argv",
                 "labels", "saves", "scopes", "loops", "saves_active",
                 "statics", "decls", "tables", "stacked", "lits", "caches")

    def __init__(self, lowerer, name):
        self.lowerer = lowerer
        self.name = name
        self.lines = []
        self.ir = []
        self.temps = 0
        self.argv = []          # [(name, size)]
        self.labels = 0
        self.saves = 0
        self.scopes = []
        self.loops = []         # [(break_label, continue_label, save_depth)]
        self.saves_active = []  # 当前词法块对应的 save 变量（由内到外）
        self.statics = []       # 函数内 static 常量（名字表、冻结位、字面量）
        self.decls = []         # 函数内自动变量（栈作用域、槽位数组）
        self.tables = 0
        self.stacked = 0
        self.lits = 0
        self.caches = 0

    # 输出
    def emit(self, c_line, ir_line=None):
        self.lines.append(c_line)
        if ir_line is not None:
            self.ir.append(ir_line)

    def emit_here(self):
        """09 §6：每条语句前一行 nb_set_here(file_id, line, col)。

        位置归 runtime 持有，生成代码只调函数、不碰 nb_here 的字段。
        """
        line, col = self.lowerer.here
        file_id = self.lowerer.module.file_id
        self.emit("nb_set_here(%d, %d, %d);" % (file_id, line, col),
                  "here %d %d %d" % (file_id, line, col))

    # 计数器
    def temp(self):
        name = "t%d" % self.temps
        self.temps += 1
        return name

    def argv_slot(self, size):
        name = "a%d" % len(self.argv)
        self.argv.append((name, size))
        return name

    def save(self):
        name = "save%d" % self.saves
        self.saves += 1
        return name

    def label(self):
        name = "L%d" % self.labels
        self.labels += 1
        return name

    # 09 §2（v3.36）：槽位名与冻结位是**编译期**静态表，运行期不分配。
    def table(self, frame):
        """为一个作用域登记 (名字表, 冻结位表)，返回两个 C 标识符。"""
        idx = self.tables
        self.tables += 1
        names = [None] * frame.count
        frozen = [0] * frame.count
        for entry in frame.entries:
            if entry.idx is None:
                continue
            names[entry.idx] = entry.name
            frozen[entry.idx] = 1 if entry.frozen else 0
        self.statics.append("static const char *const nbx_nm_%d[] = {%s};"
                            % (idx, ", ".join(cstr(n.encode("utf-8"))
                                              for n in names)))
        self.statics.append("static const uint8_t nbx_fr_%d[] = {%s};"
                            % (idx, ", ".join(str(f) for f in frozen)))
        return "nbx_nm_%d" % idx, "nbx_fr_%d" % idx

    def stack_scope(self, count):
        """为一个不逃逸的作用域登记栈上 NScope + 槽位数组。"""
        idx = self.stacked
        self.stacked += 1
        self.decls.append("NScope nbx_sc_%d;" % idx)
        self.decls.append("NbVal nbx_sl_%d[%d];" % (idx, count))
        return "nbx_sc_%d" % idx, "nbx_sl_%d" % idx

    def field_cache(self):
        """一个调用点的字段下标缓存（09 §2 v3.36）：record 字段顺序稳定，
        同一处访问（模块记录尤其如此）几乎总是命中同一个下标。"""
        name = "nbx_fc_%d" % self.caches
        self.caches += 1
        self.statics.append("static int64_t %s = -1;" % name)
        return name

    def literal(self, data):
        """登记一个字符串字面量：static NbStr，只初始化一次（不可变，可共享）。"""
        name = "nbx_lit_%d" % self.lits
        self.lits += 1
        self.statics.append("static NbStr %s = {(char *)%s, %d};"
                            % (name, cstr(data), len(data)))
        return name

    # capture：把一段输出暂存，稍后插进控制流
    def capture(self):
        return _Capture(self)

    def replay(self, capture):
        self.lines.extend(capture.lines)
        self.ir.extend(capture.ir)

    def finish(self):
        # 09 §10 第 8 条要求产物加 -Wall 无 warning：没有被 goto 用到的标签
        # 会让 GCC 报 -Wunused-label，所以收尾时把它们删掉。
        used = set(re.findall(r"goto (L\d+);", "\n".join(self.lines)))
        kept_lines = []
        for line in self.lines:
            match = re.fullmatch(r"(L\d+):;", line)
            if match and match.group(1) not in used:
                continue
            kept_lines.append(line)
        kept_ir = []
        for line in self.ir:
            match = re.fullmatch(r"(L\d+):", line)
            if match and match.group(1) not in used:
                continue
            kept_ir.append(line)
        return {"name": self.name, "lines": kept_lines, "ir": kept_ir,
                "temps": self.temps, "argv": list(self.argv),
                "statics": list(self.statics), "decls": list(self.decls)}


class _Capture:
    def __init__(self, ctx):
        self.ctx = ctx
        self.lines = []
        self.ir = []

    def __enter__(self):
        self.saved = (self.ctx.lines, self.ctx.ir)
        self.ctx.lines, self.ctx.ir = self.lines, self.ir
        return self

    def __exit__(self, exc_type, exc, tb):
        self.ctx.lines, self.ctx.ir = self.saved
        return False


# ---------------------------------------------------------------------------
# 降级器（一个模块一个实例）
# ---------------------------------------------------------------------------
class Lowerer:
    def __init__(self, info, fn_start=0):
        self.module = info
        self.glue = []
        self.fns = []
        self.next_fn = fn_start
        self.next_value = 0          # 匿名 c_bind_value 的 getter 编号
        self.glue_indices = {}       # id(node) -> <idx>（源码位置序）
        self.value_symbols = {}      # getter 名 -> (symbol, ret)
        self.ctx = None
        self.here = (1, 1)
        self.lambdas = 0             # 已降级的 lmb 个数：块体里变过 = 可能逃逸

    # ---------------------------------------------------------------- 模块

    def lower_module(self):
        self.glue_indices = _index_bindings(self.module.stmts)
        frame = Frame()
        for stmt in self.module.stmts:
            if isinstance(stmt, (Let, Var)):
                self.declare(frame, stmt.name, isinstance(stmt, Let),
                             stmt.value)

        ctx = FnCtx(self, "init_%s" % mangle(self.module.name))
        ctx.scopes.append(frame)
        self.ctx = ctx
        enter = self.scope_enter(ctx, frame, "NULL", True)
        ctx.emit("NScope *cur = %s;" % enter[0], enter[1])
        ctx.emit("(void)cur;", "(void)cur")
        for stmt in self.module.stmts:
            self.lower_stmt(stmt)

        # 模块记录 = export 列出的名字 → 值
        record = ctx.temp()
        exports = self.module.exports
        ctx.emit("%s = nb_rec_new(%d);" % (record, len(exports)),
                 "%s = rec_new %d" % (record, len(exports)))
        for position, name in enumerate(exports):
            entry, depth = self.lookup(frame, name)
            if entry is None:
                messages.panic("export %r missing from frame" % name)
            key = name.encode("utf-8")
            ctx.emit("nb_rec_key(%s, %d, %s, %d);"
                     % (record, position, cstr(key), len(key)),
                     "%s rec_key %d %s" % (record, position, name))
            value = self.load_entry(entry, depth)
            ctx.emit("nb_rec_put(%s, %d, %s);"
                     % (record, position, c_of(value)),
                     "%s rec_put %d %s" % (record, position, ir_of(value)))
        global_name = "nb_mod_%s" % mangle(self.module.name)
        ctx.emit("%s = %s;" % (global_name, record),
                 "%s = %s" % (global_name, record))
        ctx.emit("return %s;" % record, "ret %s" % record)

        return {"name": self.module.name,
                "mangled": mangle(self.module.name),
                "file_id": self.module.file_id,
                "init": ctx.finish(),
                "fns": self.fns,
                "glue": self.glue}

    # ---------------------------------------------------------------- 作用域

    def declare(self, frame, name, frozen, value_node):
        """登记一个 let/var；c_bind_value 变成动态读取名字。"""
        if isinstance(value_node, BindValue):
            getter = self.value_getter("%s_%s"
                                       % (mangle(self.module.name), name),
                                       value_node.symbol, value_node.ret)
            return frame.declare(name, 1, getter=getter)
        return frame.declare(name, frozen)

    def scope_enter(self, ctx, frame, parent, escape):
        """返回建作用域的 C 表达式（09 §2 v3.36）。

        不逃逸（块内没有创建闭包）→ 栈上 NScope + 槽位数组；逃逸或槽位过多
        → arena。名字/冻结位两种都走编译期静态表，运行期不再 nb_slot_def。
        """
        if frame.count == 0:
            return ("nb_scope_new(%s, 0, NULL, NULL)" % parent,
                    "scope_new %s 0" % parent)
        names, frozen = ctx.table(frame)
        if escape or frame.count > _STACK_SCOPE_MAX:
            return ("nb_scope_new(%s, %d, %s, %s)"
                    % (parent, frame.count, names, frozen),
                    "scope_new %s %d" % (parent, frame.count))
        scope, slots = ctx.stack_scope(frame.count)
        return ("nb_scope_stack(&%s, %s, %s, %d, %s, %s)"
                % (scope, parent, slots, frame.count, names, frozen),
                "scope_stack %s %d" % (parent, frame.count))

    def lookup(self, start_frame, name):
        """在当前作用域链里找名字；返回 (entry, depth) 或 (None, 0)。"""
        for depth, frame in enumerate(reversed(self.ctx.scopes)):
            if name in frame.table:
                return frame.table[name], depth
        return None, 0

    def resolve_symbol(self, node):
        entry, depth = self.lookup(self.ctx.scopes[-1], node.name)
        if entry is None:
            messages.error("unbound: %s" % node.name,
                           (node.file, node.line, node.col))
            raise LowerError(node.name)
        return entry, depth

    def load_entry(self, entry, depth):
        if entry.idx is None:
            temp = self.ctx.temp()
            self.ctx.emit("%s = %s();" % (temp, entry.getter),
                          "%s = %s" % (temp, entry.getter))
            return Temp(temp)
        return Atom("nb_slot_get(cur, %d, %d)" % (depth, entry.idx),
                    "slot_get %d %d" % (depth, entry.idx))

    # ---------------------------------------------------------------- 语句

    def lower_stmt(self, stmt):
        self.here = (stmt.line, stmt.col)
        ctx = self.ctx
        ctx.emit_here()
        if isinstance(stmt, (Let, Var)):
            frame = ctx.scopes[-1]
            entry = frame.table.get(stmt.name)
            if entry is None:
                messages.panic("binding %r not declared" % stmt.name)
            if entry.idx is None:
                return                       # c_bind_value：读取点求值
            value = self.lower_expr(stmt.value)
            ctx.emit("nb_slot_set(cur, 0, %d, %s);"
                     % (entry.idx, c_of(value)),
                     "slot_set 0 %d %s" % (entry.idx, ir_of(value)))
            return
        if isinstance(stmt, Assign):
            self.lower_assign(stmt)
            return
        if isinstance(stmt, Return):
            if stmt.value is None:
                ctx.emit("return nb_null();", "ret null")
            else:
                value = self.lower_expr(stmt.value)
                ctx.emit("return %s;" % c_of(value), "ret %s" % ir_of(value))
            return
        if isinstance(stmt, Break):
            self.jump_loop(0)
            return
        if isinstance(stmt, Continue):
            self.jump_loop(1)
            return
        if isinstance(stmt, ExprStmt):
            value = self.lower_expr(stmt.expr)
            if isinstance(value, Temp):
                ctx.emit("(void)%s;" % value.name, "drop %s" % value.name)
            return
        messages.panic("unknown statement %r" % (stmt,))

    def jump_loop(self, which):
        """break/continue：先按词法层数把 `cur` 还原，再 goto。

        生成代码是平铺的，跳转不会像 C 的块作用域那样自动恢复 cur；
        所以每条 break/continue 都要显式写回外层 save。
        """
        ctx = self.ctx
        label, save_depth = ctx.loops[-1][which], ctx.loops[-1][2]
        for index in range(len(ctx.saves_active) - 1, save_depth - 1, -1):
            save = ctx.saves_active[index]
            ctx.emit("cur = %s;" % save, "cur = %s" % save)
        ctx.emit("goto %s;" % label, "goto %s" % label)

    def lower_assign(self, stmt):
        ctx = self.ctx
        target = stmt.target
        if isinstance(target, Sym):
            entry, depth = self.resolve_symbol(target)
            if entry.idx is None:
                messages.error("cannot assign to c_bind_value binding: %s"
                               % target.name,
                               (target.file, target.line, target.col))
                raise LowerError(target.name)
            value = self.lower_expr(stmt.value)
            ctx.emit("nb_slot_set(cur, %d, %d, %s);"
                     % (depth, entry.idx, c_of(value)),
                     "slot_set %d %d %s"
                     % (depth, entry.idx, ir_of(value)))
            return
        if isinstance(target, Field):
            recv = self.lower_expr(target.recv)
            value = self.lower_expr(stmt.value)
            key = target.name.encode("utf-8")
            ctx.emit("nb_set_field_c(%s, %s, %d, %s, &%s);"
                     % (c_of(recv), cstr(key), len(key), c_of(value),
                        ctx.field_cache()),
                     "set_field %s %s %s"
                     % (ir_of(recv), target.name, ir_of(value)))
            return
        if isinstance(target, Index):
            recv = self.lower_expr(target.recv)
            index = self.lower_expr(target.index)
            value = self.lower_expr(stmt.value)
            ctx.emit("nb_set_at(%s, %s, %s);"
                     % (c_of(recv), c_of(index), c_of(value)),
                     "set_at %s %s %s"
                     % (ir_of(recv), ir_of(index), ir_of(value)))
            return
        messages.panic("bad assignment target %r" % (target,))

    # ---------------------------------------------------------------- 表达式

    def lower_expr(self, node):
        ctx = self.ctx
        if isinstance(node, Int):
            return Atom("nb_int(%s)" % c_int(node.value),
                        "int %s" % node.value)
        if isinstance(node, Float):
            return Atom("nb_float(%s)" % c_float(node.value),
                        "float %s" % ir_float(node.value))
        if isinstance(node, Str):
            # -ir 的 str 立即数按 04 §5.1 写成带引号的转义形式。
            # 09 §2（v3.36）：字面量是 static NbStr，求值只写 tag + 指针。
            return Atom("nb_str_ref(&%s)" % ctx.literal(node.value),
                        "str %s" % escape_bytes(node.value))
        if isinstance(node, Null):
            return Atom("nb_null()", "null")
        if isinstance(node, Sym):
            entry, depth = self.resolve_symbol(node)
            return self.load_entry(entry, depth)
        if isinstance(node, Unary):
            value = self.lower_expr(node.x)
            return self.emit_temp("%s(%s)" % (_UNARY_C[node.op], c_of(value)),
                                  "%s %s" % (_UNARY_IR[node.op],
                                             ir_of(value)))
        if isinstance(node, Binary):
            left = self.lower_expr(node.l)
            right = self.lower_expr(node.r)
            return self.emit_temp("%s(%s, %s)"
                                  % (_BINARY_C[node.op], c_of(left),
                                     c_of(right)),
                                  "%s %s %s"
                                  % (_BINARY_IR[node.op], ir_of(left),
                                     ir_of(right)))
        if isinstance(node, Compare):
            return self.lower_compare(node)
        if isinstance(node, Logical):
            return self.lower_logical(node)
        if isinstance(node, Call):
            return self.lower_call(node)
        if isinstance(node, Index):
            recv = self.lower_expr(node.recv)
            index = self.lower_expr(node.index)
            return self.emit_temp("nb_at(%s, %s)"
                                  % (c_of(recv), c_of(index)),
                                  "at %s %s" % (ir_of(recv), ir_of(index)))
        if isinstance(node, Field):
            recv = self.lower_expr(node.recv)
            key = node.name.encode("utf-8")
            return self.emit_temp("nb_field_c(%s, %s, %d, &%s)"
                                  % (c_of(recv), cstr(key), len(key),
                                     ctx.field_cache()),
                                  "field %s %s" % (ir_of(recv), node.name))
        if isinstance(node, Block):
            return self.lower_block(node)
        if isinstance(node, If):
            return self.lower_if(node)
        if isinstance(node, While):
            return self.lower_while(node)
        if isinstance(node, For):
            return self.lower_for(node)
        if isinstance(node, Match):
            return self.lower_match(node)
        if isinstance(node, Lambda):
            return self.lower_lambda(node)
        if isinstance(node, Record):
            return self.lower_record(node)
        if isinstance(node, Array):
            return self.lower_array(node)
        if isinstance(node, _BIND_TYPES):
            return self.lower_bind_func(node)
        if isinstance(node, BindValue):
            key = "%s_tmp%d" % (mangle(self.module.name), self.next_value)
            self.next_value += 1
            getter = self.value_getter(key, node.symbol, node.ret)
            temp = ctx.temp()
            ctx.emit("%s = %s();" % (temp, getter),
                     "%s = %s" % (temp, getter))
            return Temp(temp)
        if isinstance(node, Import):
            mangled = mangle(node.module)
            return Atom("nb_mod_%s" % mangled, "mod %s" % mangled)
        messages.panic("unknown expression %r" % (node,))

    def emit_temp(self, c_expr, ir_expr):
        temp = self.ctx.temp()
        self.ctx.emit("%s = %s;" % (temp, c_expr),
                      "%s = %s" % (temp, ir_expr))
        return Temp(temp)

    def lower_compare(self, node):
        left = self.lower_expr(node.l)
        right = self.lower_expr(node.r)
        if node.op == "not in":
            inner = self.emit_temp("nb_in(%s, %s)"
                                   % (c_of(left), c_of(right)),
                                   "in %s %s"
                                   % (ir_of(left), ir_of(right)))
            return self.emit_temp("nb_not(%s)" % c_of(inner),
                                  "not %s" % ir_of(inner))
        if node.op == "is not":
            inner = self.emit_temp("nb_is(%s, %s)"
                                   % (c_of(left), c_of(right)),
                                   "is %s %s"
                                   % (ir_of(left), ir_of(right)))
            return self.emit_temp("nb_not(%s)" % c_of(inner),
                                  "not %s" % ir_of(inner))
        return self.emit_temp("%s(%s, %s)"
                              % (_COMPARE_C[node.op], c_of(left),
                                 c_of(right)),
                              "%s %s %s"
                              % (_COMPARE_IR[node.op], ir_of(left),
                                 ir_of(right)))

    def lower_logical(self, node):
        ctx = self.ctx
        left = self.lower_expr(node.l)
        with ctx.capture() as right_cap:
            right = self.lower_expr(node.r)
        result = ctx.temp()
        end = ctx.label()
        ctx.emit("%s = %s;" % (result, c_of(left)),
                 "%s = %s" % (result, ir_of(left)))
        if node.op == "and":
            ctx.emit("if (!nb_truth(%s)) goto %s;" % (result, end),
                     "br_false %s %s" % (result, end))
            ctx.replay(right_cap)
            ctx.emit("%s = %s;" % (result, c_of(right)),
                     "%s = %s" % (result, ir_of(right)))
            ctx.emit("%s = nb_int(nb_truth(%s));" % (result, result),
                     "%s = norm %s" % (result, result))
            ctx.emit("%s:;" % end, "%s:" % end)
        else:
            false_label = ctx.label()
            ctx.emit("if (!nb_truth(%s)) goto %s;" % (result, false_label),
                     "br_false %s %s" % (result, false_label))
            ctx.emit("%s = nb_int(1);" % result, "%s = int 1" % result)
            ctx.emit("goto %s;" % end, "goto %s" % end)
            ctx.emit("%s:;" % false_label, "%s:" % false_label)
            ctx.replay(right_cap)
            ctx.emit("%s = %s;" % (result, c_of(right)),
                     "%s = %s" % (result, ir_of(right)))
            ctx.emit("%s = nb_int(nb_truth(%s));" % (result, result),
                     "%s = norm %s" % (result, result))
            ctx.emit("%s:;" % end, "%s:" % end)
        return Temp(result)

    def lower_call(self, node):
        ctx = self.ctx
        callee = self.lower_expr(node.callee)
        args = [self.lower_expr(arg) for arg in node.args]
        result = ctx.temp()
        if args:
            array = ctx.argv_slot(len(args))
            for position, value in enumerate(args):
                ctx.emit("%s[%d] = %s;"
                         % (array, position, c_of(value)),
                         "%s[%d] = %s"
                         % (array, position, ir_of(value)))
            ctx.emit("%s = nb_call(%s, %s, %d);"
                     % (result, c_of(callee), array, len(args)),
                     "%s = call %s %s %d"
                     % (result, ir_of(callee), array, len(args)))
        else:
            ctx.emit("%s = nb_call(%s, NULL, 0);" % (result, c_of(callee)),
                     "%s = call %s NULL 0" % (result, ir_of(callee)))
        return Temp(result)

    # ---------------------------------------------------------------- 复杂表达式

    def lower_block(self, node):
        ctx = self.ctx
        frame = Frame()
        for stmt in node.body:
            if isinstance(stmt, (Let, Var)):
                self.declare(frame, stmt.name, isinstance(stmt, Let),
                             stmt.value)
        # 09 §2（v3.36）：没有绑定的块不建作用域。depth 是从 scopes 链尾数
        # 出来的，少压一层 frame 就自动少一层 depth，不需要额外重映射。
        if frame.count == 0:
            # 不建作用域，也**不压 frame**：depth 直接从运行期真实的链上数。
            for stmt in self.body_prefix(node):
                self.lower_stmt(stmt)
            value = self.block_tail(node)
            result = ctx.temp()
            ctx.emit("%s = %s;" % (result, c_of(value)),
                     "%s = %s" % (result, ir_of(value)))
            return Temp(result)

        save = ctx.save()
        lambdas_before = self.lambdas
        ctx.scopes.append(frame)
        ctx.saves_active.append(save)
        result = ctx.temp()
        try:
            # 先降级块体再决定栈/堆：块体内出现 lmb 就可能被闭包捕获。
            with ctx.capture() as body_cap:
                for stmt in self.body_prefix(node):
                    self.lower_stmt(stmt)
                value = self.block_tail(node)
                # 结果必须在恢复 cur 之前写出来：块尾可能是 nb_slot_get(cur, ...)。
                ctx.emit("%s = %s;" % (result, c_of(value)),
                         "%s = %s" % (result, ir_of(value)))
        finally:
            ctx.saves_active.pop()
            ctx.scopes.pop()
        enter = self.scope_enter(ctx, frame, save,
                                 self.lambdas != lambdas_before)
        ctx.emit("NScope *%s = cur;" % save, "%s = cur" % save)
        ctx.emit("cur = %s;" % enter[0], enter[1])
        ctx.replay(body_cap)
        ctx.emit("cur = %s;" % save, "cur = %s" % save)
        return Temp(result)

    def body_prefix(self, block):
        """块里除"尾表达式"之外的语句（尾表达式由 block_tail 单独降级）。"""
        body = block.body
        if body and isinstance(body[-1], ExprStmt) and not body[-1].semi:
            return body[:-1]
        return body

    def block_tail(self, block):
        body = block.body
        if body and isinstance(body[-1], ExprStmt) and not body[-1].semi:
            stmt = body[-1]
            self.here = (stmt.line, stmt.col)
            self.ctx.emit_here()
            return self.lower_expr(stmt.expr)
        return Atom("nb_null()", "null")

    def lower_if(self, node):
        ctx = self.ctx
        cond = self.lower_expr(node.cond)
        with ctx.capture() as then_cap:
            then_value = self.lower_expr(node.then)
        else_cap = None
        else_value = None
        if node.els is not None:
            with ctx.capture() as cap:
                else_value = self.lower_expr(node.els)
            else_cap = cap
        result = ctx.temp()
        l_else = ctx.label()
        l_end = ctx.label()
        ctx.emit("if (!nb_truth(%s)) goto %s;" % (c_of(cond), l_else),
                 "br_false %s %s" % (ir_of(cond), l_else))
        ctx.replay(then_cap)
        ctx.emit("%s = %s;" % (result, c_of(then_value)),
                 "%s = %s" % (result, ir_of(then_value)))
        ctx.emit("goto %s;" % l_end, "goto %s" % l_end)
        ctx.emit("%s:;" % l_else, "%s:" % l_else)
        if else_cap is None:
            ctx.emit("%s = nb_null();" % result, "%s = null" % result)
        else:
            ctx.replay(else_cap)
            ctx.emit("%s = %s;" % (result, c_of(else_value)),
                     "%s = %s" % (result, ir_of(else_value)))
        ctx.emit("%s:;" % l_end, "%s:" % l_end)
        return Temp(result)

    def lower_while(self, node):
        ctx = self.ctx
        l_start = ctx.label()
        l_end = ctx.label()
        l_break = ctx.label()
        # 循环标签必须在降级循环体之前入栈，body 里的 break/continue 才看得到。
        ctx.loops.append((l_break, l_start, len(ctx.saves_active)))
        try:
            with ctx.capture() as cond_cap:
                cond = self.lower_expr(node.cond)
            with ctx.capture() as body_cap:
                body_value = self.lower_expr(node.body)
        finally:
            ctx.loops.pop()
        result = ctx.temp()
        ctx.emit("%s = nb_null();" % result, "%s = null" % result)
        ctx.emit("%s:;" % l_start, "%s:" % l_start)
        ctx.replay(cond_cap)
        ctx.emit("if (!nb_truth(%s)) goto %s;" % (c_of(cond), l_end),
                 "br_false %s %s" % (ir_of(cond), l_end))
        ctx.replay(body_cap)
        if isinstance(body_value, Temp):
            ctx.emit("(void)%s;" % body_value.name,
                     "drop %s" % body_value.name)
        ctx.emit("goto %s;" % l_start, "goto %s" % l_start)
        ctx.emit("%s:;" % l_end, "%s:" % l_end)
        ctx.emit("%s:;" % l_break, "%s:" % l_break)
        return Temp(result)

    def lower_for(self, node):
        ctx = self.ctx
        iter_value = self.lower_expr(node.iter)
        length = ctx.temp()
        index = ctx.temp()
        item = ctx.temp()

        frame = Frame()
        loop_entry = frame.declare(node.name, node.mode == "let")
        for stmt in node.body.body:
            if isinstance(stmt, (Let, Var)):
                self.declare(frame, stmt.name, isinstance(stmt, Let),
                             stmt.value)

        l_start = ctx.label()
        l_cont = ctx.label()
        l_end = ctx.label()
        l_break = ctx.label()
        ctx.loops.append((l_break, l_cont, len(ctx.saves_active)))
        lambdas_before = self.lambdas
        save = ctx.save()
        try:
            with ctx.capture() as body_cap:
                ctx.scopes.append(frame)
                ctx.saves_active.append(save)
                try:
                    ctx.emit("nb_slot_set(cur, 0, %d, %s);"
                             % (loop_entry.idx, item),
                             "slot_set 0 %d %s" % (loop_entry.idx, item))
                    for stmt in self.body_prefix(node.body):
                        self.lower_stmt(stmt)
                    body_value = self.block_tail(node.body)
                finally:
                    ctx.saves_active.pop()
                    ctx.scopes.pop()
                enter = self.scope_enter(ctx, frame, save,
                                         self.lambdas != lambdas_before)
                body_cap.lines[0:0] = ["NScope *%s = cur;" % save,
                                       "cur = %s;" % enter[0]]
                body_cap.ir[0:0] = ["%s = cur" % save, enter[1]]
                ctx.emit("cur = %s;" % save, "cur = %s" % save)
                if isinstance(body_value, Temp):
                    ctx.emit("(void)%s;" % body_value.name,
                             "drop %s" % body_value.name)
        finally:
            ctx.loops.pop()

        result = ctx.temp()
        ctx.emit("%s = nb_iter_len(%s);" % (length, c_of(iter_value)),
                 "%s = iter_len %s" % (length, ir_of(iter_value)))
        ctx.emit("%s = nb_int(0);" % index, "%s = int 0" % index)
        ctx.emit("%s = nb_null();" % result, "%s = null" % result)
        ctx.emit("%s:;" % l_start, "%s:" % l_start)
        ctx.emit("if (%s.u.i >= %s.u.i) goto %s;" % (index, length, l_end),
                 "br_ge %s %s %s" % (index, length, l_end))
        ctx.emit("%s = nb_iter_at(%s, %s);"
                 % (item, c_of(iter_value), index),
                 "%s = iter_at %s %s"
                 % (item, ir_of(iter_value), index))
        ctx.replay(body_cap)
        ctx.emit("%s:;" % l_cont, "%s:" % l_cont)
        ctx.emit("%s = nb_add(%s, nb_int(1));" % (index, index),
                 "%s = add %s int 1" % (index, index))
        ctx.emit("goto %s;" % l_start, "goto %s" % l_start)
        ctx.emit("%s:;" % l_end, "%s:" % l_end)
        ctx.emit("%s:;" % l_break, "%s:" % l_break)
        return Temp(result)

    def lower_match(self, node):
        ctx = self.ctx
        subject = self.lower_expr(node.subject)
        arms = []
        for arm in node.arms:
            guard = None
            guard_cap = None
            if arm.guard is not None:
                with ctx.capture() as cap:
                    guard = self.lower_expr(arm.guard)
                guard_cap = cap
            with ctx.capture() as body_cap:
                body_value = self.lower_expr(arm.body)
            arms.append((arm.pattern, guard_cap, guard, body_cap,
                         body_value))
        result = ctx.temp()
        l_end = ctx.label()
        for pattern, guard_cap, guard, body_cap, body_value in arms:
            next_label = ctx.label()
            condition = match_condition(pattern, c_of(subject))
            if condition is not None:
                ctx.emit("if (!%s) goto %s;" % (condition, next_label),
                         "br_false %s %s" % (condition, next_label))
            if guard_cap is not None:
                ctx.replay(guard_cap)
                ctx.emit("if (!nb_truth(%s)) goto %s;"
                         % (c_of(guard), next_label),
                         "br_false %s %s" % (c_of(guard), next_label))
            ctx.replay(body_cap)
            ctx.emit("%s = %s;" % (result, c_of(body_value)),
                     "%s = %s" % (result, ir_of(body_value)))
            ctx.emit("goto %s;" % l_end, "goto %s" % l_end)
            ctx.emit("%s:;" % next_label, "%s:" % next_label)
        ctx.emit("%s = nb_null();" % result, "%s = null" % result)
        ctx.emit("%s:;" % l_end, "%s:" % l_end)
        return Temp(result)

    def lower_lambda(self, node):
        outer = self.ctx
        fn_id = self.next_fn
        self.next_fn += 1
        fn_ctx = FnCtx(self, "fn_%d" % fn_id)

        frame = Frame()
        param_entries = []
        for param in node.params:
            entry = frame.declare(param.name, param.mode == "let")
            param_entries.append(entry)
        for stmt in node.body.body:
            if isinstance(stmt, (Let, Var)):
                self.declare(frame, stmt.name, isinstance(stmt, Let),
                             stmt.value)

        # 函数体作用域 = 外层作用域链 + 自己的块；depth 从这个链尾算起。
        fn_ctx.scopes = list(outer.scopes)
        fn_ctx.scopes.append(frame)
        self.ctx = fn_ctx
        self.lambdas += 1
        lambdas_before = self.lambdas
        result = fn_ctx.temp()
        try:
            with fn_ctx.capture() as body_cap:
                for stmt in self.body_prefix(node.body):
                    self.lower_stmt(stmt)
                value = self.block_tail(node.body)
                fn_ctx.emit("%s = %s;" % (result, c_of(value)),
                            "%s = %s" % (result, ir_of(value)))
                fn_ctx.emit("return %s;" % result, "ret %s" % result)
        finally:
            fn_ctx.scopes.pop()
            self.ctx = outer
        enter = self.scope_enter(fn_ctx, frame, "env",
                                 self.lambdas != lambdas_before)
        head_lines = ["NScope *cur = %s;" % enter[0], "(void)cur;"]
        head_ir = [enter[1], "(void)cur"]
        if not node.params:
            head_lines.append("(void)argv;")
            head_ir.append("(void)argv")
        head_lines.append("nb_arity(argc, %d);" % len(node.params))
        head_ir.append("arity %d" % len(node.params))
        for position, entry in enumerate(param_entries):
            head_lines.append("nb_slot_set(cur, 0, %d, argv[%d]);"
                              % (entry.idx, position))
            head_ir.append("slot_set 0 %d argv %d" % (entry.idx, position))
        fn_ctx.lines[0:0] = head_lines
        fn_ctx.ir[0:0] = head_ir
        fn_ctx.replay(body_cap)

        fn = fn_ctx.finish()
        fn["id"] = fn_id
        fn["file_id"] = self.module.file_id
        fn["line"] = node.line
        fn["col"] = node.col
        fn["params"] = len(node.params)
        self.fns.append(fn)

        closure = outer.temp()
        outer.emit("%s = nb_closure_new((void *)fn_%d, cur, %d);"
                   % (closure, fn_id, len(node.params)),
                   "%s = closure fn_%d %d"
                   % (closure, fn_id, len(node.params)))
        return Temp(closure)

    def lower_record(self, node):
        ctx = self.ctx
        values = [self.lower_expr(field.value) for field in node.fields]
        result = ctx.temp()
        ctx.emit("%s = nb_rec_new(%d);" % (result, len(node.fields)),
                 "%s = rec_new %d" % (result, len(node.fields)))
        for position, field in enumerate(node.fields):
            key = field.name.encode("utf-8")
            ctx.emit("nb_rec_key(%s, %d, %s, %d);"
                     % (result, position, cstr(key), len(key)),
                     "%s rec_key %d %s" % (result, position, field.name))
        for position, value in enumerate(values):
            ctx.emit("nb_rec_put(%s, %d, %s);"
                     % (result, position, c_of(value)),
                     "%s rec_put %d %s"
                     % (result, position, ir_of(value)))
        return Temp(result)

    def lower_array(self, node):
        ctx = self.ctx
        values = [self.lower_expr(element) for element in node.elements]
        result = ctx.temp()
        ctx.emit("%s = nb_arr_new(%d);" % (result, len(node.elements)),
                 "%s = arr_new %d" % (result, len(node.elements)))
        for position, value in enumerate(values):
            ctx.emit("nb_arr_put(%s, %d, %s);"
                     % (result, position, c_of(value)),
                     "%s arr_put %d %s"
                     % (result, position, ir_of(value)))
        return Temp(result)

    # ---------------------------------------------------------------- FFI

    def lower_bind_func(self, node):
        glue_name, wrap_name, arity = self.make_glue(node)
        closure = self.ctx.temp()
        self.ctx.emit("%s = nb_closure_new((void *)%s, cur, %d);"
                      % (closure, wrap_name, arity),
                      "%s = closure %s %d" % (closure, wrap_name, arity))
        return Temp(closure)

    def make_glue(self, node):
        marker = self.glue_indices.get(id(node))
        if marker is None:
            messages.panic("binding node missing from <idx> table")
        glue_name = "nb_c_%s_g%d" % (mangle(self.module.name), marker)
        wrap_name = "nb_wrap_%s_g%d" % (mangle(self.module.name), marker)
        _emit_glue(self.glue, glue_name, wrap_name, node)
        arity = _bind_arity(node)
        return glue_name, wrap_name, arity

    def value_getter(self, binding_key, symbol, ret):
        """c_bind_value 的零参 getter；同名不同符号时加确定性后缀。"""
        base = "nb_v_%s" % _sanitize(binding_key)
        name = base
        suffix = 1
        while name in self.value_symbols \
                and self.value_symbols[name] != (symbol, ret):
            name = "%s_v%d" % (base, suffix)
            suffix += 1
        if name in self.value_symbols:
            return name
        self.value_symbols[name] = (symbol, ret)
        lines = ["static NbVal %s(void) {" % name]
        lines.extend(_return_conversion("    ", symbol.decode("ascii"), ret,
                                        symbol))
        lines.append("}")
        lines.append("")
        self.glue.extend(lines)
        return name


# ---------------------------------------------------------------------------
# FFI glue 生成
# ---------------------------------------------------------------------------
class _SymbolNode:
    """兼容占位：历史上给 _return_conversion 用的最小节点。"""


def _glue_c_args(node):
    """把角色表展开成 C 实参提取代码与调用实参列表。"""
    lines = []
    args = []
    handles = []
    buffer = None                          # ("out_bytes"|"out_buf", buf, extra)
    lang = 0
    for position, role in enumerate(node.params):
        if role == "rest":
            args.append("av + %d" % lang)
            args.append("n - %d" % lang)
            continue
        if role == "int":
            var = "x%d" % position
            lines.append("    int64_t %s = nb_arg_int(av[%d], %s);"
                         % (var, lang, cstr(node.symbol)))
            args.append(var)
        elif role == "float":
            var = "x%d" % position
            lines.append("    double %s = nb_arg_float(av[%d], %s);"
                         % (var, lang, cstr(node.symbol)))
            args.append(var)
        elif role == "str":
            ptr = "p%d" % position
            length = "l%d" % position
            lines.append("    size_t %s = 0;" % length)
            lines.append("    const char *%s = nb_arg_str(av[%d], %s, &%s);"
                         % (ptr, lang, cstr(node.symbol), length))
            # 外部 C 的原型可能是 Bytef* / uLongf* 之类，先转 void*。
            args.append("(const void *)" + ptr)
            args.append(length)
        elif role == "cstr":
            # 只认 NUL 的 API：只要指针，不要长度（07 §2）。
            ptr = "p%d" % position
            length = "l%d" % position
            lines.append("    size_t %s = 0;" % length)
            lines.append("    const char *%s = nb_arg_str(av[%d], %s, &%s);"
                         % (ptr, lang, cstr(node.symbol), length))
            args.append(ptr)
        elif role == "value":
            var = "x%d" % position
            lines.append("    NbVal %s = av[%d];" % (var, lang))
            args.append(var)
        elif role == "handle":
            var = "h%d" % position
            lines.append("    NbHandle *%s = nb_arg_handle(av[%d], %s);"
                         % (var, lang, cstr(node.symbol)))
            # 语言 null 传 NULL（07 §2）：h 为 NULL 时实参就是空指针。
            args.append("(%s ? %s->p : NULL)" % (var, var))
            handles.append(var)
        elif role == "out_bytes":
            cap = "cap%d" % position
            buf = "buf%d" % position
            length = "clen%d" % position
            lines.append("    int64_t %s = nb_arg_int(av[%d], %s);"
                         % (cap, lang, cstr(node.symbol)))
            lines.append("    char *%s = nb_bytes_alloc(%s);" % (buf, cap))
            lines.append("    size_t %s = (size_t)%s;" % (length, cap))
            args.append("(void *)" + buf)
            args.append("(void *)&" + length)
            buffer = ("out_bytes", buf, length)
        elif role == "out_buf":
            # 容量是值，长度由 C 的返回值报（07 §2、§3）。
            cap = "cap%d" % position
            buf = "buf%d" % position
            lines.append("    int64_t %s = nb_arg_int(av[%d], %s);"
                         % (cap, lang, cstr(node.symbol)))
            lines.append("    char *%s = nb_bytes_alloc(%s);" % (buf, cap))
            args.append("(void *)" + buf)
            args.append("(size_t)%s" % cap)
            buffer = ("out_buf", buf, cap)
        elif role == "int_ptr":
            var = "ptr%d" % position
            lines.append("    int64_t *%s = (int64_t *)nb_arena_zero("
                         "(int64_t)sizeof(int64_t));" % var)
            lines.append("    *%s = nb_arg_int(av[%d], %s);"
                         % (var, lang, cstr(node.symbol)))
            args.append(var)
        elif role == "float_ptr":
            var = "ptr%d" % position
            lines.append("    double *%s = (double *)nb_arena_zero("
                         "(int64_t)sizeof(double));" % var)
            lines.append("    *%s = nb_arg_float(av[%d], %s);"
                         % (var, lang, cstr(node.symbol)))
            args.append(var)
        else:
            messages.panic("bad parameter role %r" % (role,))
        lang += 1
    return lines, args, handles, buffer


def _return_conversion(indent, call, ret, symbol, buffer=None):
    """返回角色 → 一段 C 代码（含 return）。"""
    binding = cstr(symbol)
    lines = []
    pad = indent
    if ret == "value":
        lines.append("%sNbVal rv = %s;" % (pad, call))
        lines.append("%sreturn rv;" % pad)
    elif ret == "int":
        lines.append("%sreturn nb_scalar_int((int64_t)(%s));" % (pad, call))
    elif ret == "float":
        lines.append("%sreturn nb_scalar_float((double)(%s));" % (pad, call))
    elif ret == "str":
        lines.append("%sconst char *rv = (const char *)(%s);" % (pad, call))
        lines.append("%sreturn nb_scalar_str(rv);" % pad)
    elif ret in ("handle", "handle!"):
        lines.append("%svoid *rv = (void *)(%s);" % (pad, call))
        if ret == "handle!":
            lines.append("%sreturn nb_handle_require(rv, %s);"
                         % (pad, binding))
        else:
            lines.append("%sreturn nb_handle_or_null(rv);" % pad)
    elif ret == "status":
        lines.append("%sint64_t rv = (int64_t)(%s);" % (pad, call))
        lines.append("%sif (rv != 0) nb_panic_status(%s, rv);"
                     % (pad, binding))
        lines.append("%sreturn nb_null();" % pad)
    elif ret == "bytes":
        kind, buf, extra = buffer
        if kind == "out_bytes":
            # 长度是 C 通过 size_t* 写回的。
            lines.append("%s(void)(%s);" % (pad, call))
            lines.append("%sreturn nb_str_take(%s, %s);" % (pad, buf, extra))
        else:
            # 长度取 C 的返回值：<0 当 0，>容量按容量截断（07 §3）。
            lines.append("%sint64_t rv = (int64_t)(%s);" % (pad, call))
            lines.append("%sif (rv < 0) rv = 0;" % pad)
            lines.append("%sif (rv > %s) rv = %s;" % (pad, extra, extra))
            lines.append("%sreturn nb_str_take(%s, rv);" % (pad, buf))
    elif ret == "none":
        lines.append("%s(void)(%s);" % (pad, call))
        lines.append("%sreturn nb_null();" % pad)
    else:
        messages.panic("bad return role %r" % (ret,))
    return lines


_CLOSE_LIKE = frozenset(("close", "fclose", "pclose", "closedir", "free",
                         "munmap", "destroy", "release"))


def _is_close_like(symbol):
    name = symbol.decode("ascii", "replace")
    return name.rsplit("_", 1)[-1] in _CLOSE_LIKE


def _bind_arity(node):
    """绑定的语言侧元数；只有 c_bind_func 可能是变参（rest）。"""
    if isinstance(node, BindFunc):
        return _glue_arity(node)
    if isinstance(node, (BindField, BindDeref)):
        return 1
    if isinstance(node, (BindFieldSet, BindDerefSet)):
        return 2
    return 0                                    # BindAlloc


def _bind_who(node):
    """glue 的角色错误里用的 <who>：有 C 符号用符号，其余用类型/字段名。"""
    if isinstance(node, BindFunc):
        return cstr(node.symbol)
    if isinstance(node, (BindField, BindFieldSet)):
        return cstr(("%s.%s" % (node.ctype, node.field)).encode("ascii"))
    return cstr(node.ctype.encode("ascii"))


def _bind_op_glue(glue_name, node):
    """c_bind_field / _set / _deref / _set / _alloc 的固定生成形状（07 §8.2）。"""
    arity = _bind_arity(node)
    who = _bind_who(node)
    lines = ["static NbVal %s(NbVal *av, int64_t n) {" % glue_name,
             "    if (n != %d) nb_panic_arity(%d, n);" % (arity, arity)]
    if isinstance(node, BindAlloc):
        lines.append("    (void)av;")
        lines.append("    return nb_handle_from(nb_arena_zero("
                     "(int64_t)sizeof(%s)));" % node.ctype)
        lines.append("}")
        return lines

    lines.append("    NbHandle *h0 = nb_arg_handle(av[0], %s);" % who)
    if isinstance(node, BindField):
        expr = "((%s *)h0->p)->%s" % (node.ctype, node.field)
        lines.extend(_value_conversion("    ", expr, node.role))
    elif isinstance(node, BindDeref):
        expr = "*(%s *)h0->p" % node.ctype
        lines.extend(_value_conversion("    ", expr, node.role))
    elif isinstance(node, BindFieldSet):
        right = ("nb_arg_int(av[1], %s)" if node.role == "int"
                 else "nb_arg_float(av[1], %s)") % who
        lines.append("    ((%s *)h0->p)->%s = %s;"
                     % (node.ctype, node.field, right))
        lines.append("    return nb_null();")
    elif isinstance(node, BindDerefSet):
        right = ("nb_arg_int(av[1], %s)" if node.role == "int"
                 else "nb_arg_float(av[1], %s)") % who
        lines.append("    *(%s *)h0->p = %s;" % (node.ctype, right))
        lines.append("    return nb_null();")
    else:
        messages.panic("bad bind node %r" % (node,))
    lines.append("}")
    return lines


def _value_conversion(indent, expr, role):
    """c_bind_field / c_bind_deref 的读角色 → return 行（07 §8.2）。"""
    if role == "int":
        return ["%sreturn nb_scalar_int((int64_t)(%s));" % (indent, expr)]
    if role == "float":
        return ["%sreturn nb_scalar_float((double)(%s));" % (indent, expr)]
    if role == "handle":
        return ["%sreturn nb_handle_or_null((void *)(%s));" % (indent, expr)]
    if role == "str":
        return ["%sreturn nb_scalar_str((const char *)(%s));" % (indent, expr)]
    messages.panic("bad field role %r" % (role,))


def _emit_glue(out_lines, glue_name, wrap_name, node):
    """生成一个绑定表达式对应的 glue 与闭包适配函数。"""
    if isinstance(node, BindFunc):
        lines = _bind_func_glue(glue_name, node)
    else:
        lines = _bind_op_glue(glue_name, node)
    lines.append("")
    lines.append("static NbVal %s(NScope *env, NbVal *av, int64_t n) {"
                 % wrap_name)
    lines.append("    (void)env;")
    lines.append("    return %s(av, n);" % glue_name)
    lines.append("}")
    lines.append("")
    out_lines.extend(lines)


def _bind_func_glue(glue_name, node):
    """c_bind_func：角色转换 + 调用 + 关闭类置空。"""
    args_lines, c_args, handles, out_bytes = _glue_c_args(node)
    fixed = _glue_arity(node)
    if fixed < 0:
        minimum = sum(1 for role in node.params if role != "rest")
        check = "    if (n < %d) nb_panic_arity(%d, n);" % (minimum, minimum)
    else:
        check = "    if (n != %d) nb_panic_arity(%d, n);" % (fixed, fixed)

    call = "%s(%s)" % (node.symbol.decode("ascii"),
                       ", ".join(c_args) if c_args else "")
    body = list(args_lines)
    conversion = _return_conversion("    ", call, node.ret, node.symbol,
                                    out_bytes)
    if handles and _is_close_like(node.symbol):
        for var in handles:
            conversion.insert(len(conversion) - 1,
                              "    if (%s != NULL) %s->p = NULL;"
                              % (var, var))
    body.extend(conversion)

    lines = ["static NbVal %s(NbVal *av, int64_t n) {" % glue_name, check]
    if not node.params:
        lines.append("    (void)av;")
    lines.extend(body)
    lines.append("}")
    return lines


# ---------------------------------------------------------------------------
# C / IR 文本工具与常量表
# ---------------------------------------------------------------------------
def cstr(data):
    """字节串 → C 字符串字面量；非可打印字节用三位八进制，避免 \\x 吞字符。"""
    out = ['"']
    for b in data:
        if b == 0x22:
            out.append('\\"')
        elif b == 0x5C:
            out.append("\\\\")
        elif b == 0x0A:
            out.append("\\n")
        elif b == 0x09:
            out.append("\\t")
        elif 0x20 <= b <= 0x7E:
            out.append(chr(b))
        else:
            out.append("\\%03o" % b)
    out.append('"')
    return "".join(out)


def c_int(value):
    """整数 → C 的 int64 字面量；INT64_MIN 不能写成负字面量。"""
    if value == INT_MIN:
        return "(-9223372036854775807LL - 1LL)"
    return "%dLL" % value


def c_float(value):
    """float → C 字面量：纯 %.17g（09 §10 第 7 条；补 ".0" 只在调试输出里）。"""
    return "%.17g" % value


def ir_float(value):
    """-ir 的浮点立即数：%.17g 并补 ".0"（04 §5.1）。"""
    return debug_float(value)


def _sanitize(name):
    return "".join(ch if (ch.isalnum() or ch == "_") else "_" for ch in name)


def _glue_arity(node):
    fixed = sum(1 for role in node.params if role != "rest")
    return -1 if "rest" in node.params else fixed


def match_condition(pattern, subject_c):
    """match 模式 → C 判定表达式；`_` 返回 None（永远命中）。"""
    if isinstance(pattern, Wild):
        return None
    if isinstance(pattern, Int):
        return "nb_match_int(%s, %s)" % (subject_c, c_int(pattern.value))
    if isinstance(pattern, Float):
        return "nb_match_float(%s, %s)" % (subject_c, c_float(pattern.value))
    if isinstance(pattern, Str):
        return "nb_match_str(%s, %s, %d)" % (subject_c, cstr(pattern.value),
                                             len(pattern.value))
    if isinstance(pattern, Null):
        return "nb_match_null(%s)" % subject_c
    messages.panic("bad match pattern %r" % (pattern,))


_UNARY_C = {"-": "nb_negate", "~": "nb_not_bits", "not": "nb_not"}
_UNARY_IR = {"-": "negate", "~": "not_bits", "not": "not"}
_BINARY_C = {
    "+": "nb_add", "-": "nb_sub", "*": "nb_mul", "/": "nb_div",
    "%": "nb_mod", "&": "nb_and", "|": "nb_or", "^": "nb_xor",
    "<<": "nb_shl", ">>": "nb_shr",
}
_BINARY_IR = {
    "+": "add", "-": "sub", "*": "mul", "/": "div", "%": "mod",
    "&": "and", "|": "or", "^": "xor", "<<": "shl", ">>": "shr",
}
_COMPARE_C = {
    "<": "nb_lt", "<=": "nb_le", ">": "nb_gt", ">=": "nb_ge",
    "==": "nb_eq", "!=": "nb_ne", "is": "nb_is", "in": "nb_in",
}
_COMPARE_IR = {
    "<": "lt", "<=": "le", ">": "gt", ">=": "ge",
    "==": "eq", "!=": "ne", "is": "is", "in": "in",
}


# ---------------------------------------------------------------------------
# 模块级入口（spec/04-interfaces.md §3：lower.lower(ast, ctx)）
# ---------------------------------------------------------------------------
def lower(order, file_ids=None):
    """按模块初始化顺序降级全部模块；函数编号跨模块连续（09 §3）。"""
    result = []
    next_fn = 0
    for info in order:
        lowering = Lowerer(info, fn_start=next_fn)
        module = lowering.lower_module()
        next_fn = lowering.next_fn
        result.append(module)
    return result
