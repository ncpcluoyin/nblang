# -*- coding: utf-8 -*-
"""parser - 把 token 序列解析成 AST（spec/00-syntax.md §3、04-interfaces.md §2）。

设计要点
--------

1. **一切表达式**：块、if、while、for、match、lmb、record、数组、调用都有值。
   只有绑定、赋值、return、break、continue 是语句。块尾"不带分号的表达式
   语句"就是块的值，带分号则值被丢弃（00 §4）。
2. **优先级照抄 Python**：一元 `- ~` → `* / %` → `+ -` → 移位 → `&` → `^`
   → `|` → 比较（含 in / is / not in / is not）→ `not` → `and` → `or`。
   注意 `not` 在比较**之下**，所以 `not 5 in xs` 读作 `not (5 in xs)`；
   00-syntax.md §2 的表格把 `not` 写进了一元层，与 changelog v2.0 和例子
   矛盾，这里按 changelog 与例子（Python 语义）实现。
3. **名字只剩两条路**：`let` 与 `var`。`lmb` 的参数、`for` 变量都必须带
   `let`/`var`（v3.7），`match` 模式不引入名字。
4. `import` 是表达式，但只允许出现在顶层 `let x = import("m")` 的右侧；
   这里解析出 Import 节点，位置合法性在 modules.validate 里统一检查。
5. `export` / `c_header` / `c_link` 不是 AST 节点（04 §2.2）：parser 消费
   它们的语法但不产生节点；扫描期已经拿走了真正需要的信息。

错误处理：parser 只调 messages.error，然后抛 ParseError 中止本模块，
由 nblc.py 统一决定退出码（04 §6）。
"""

from dataclasses import dataclass, fields, is_dataclass

import messages
from util import INT_MIN, INT_MAX, debug_float


# ---------------------------------------------------------------------------
# 保留字。除 00 §1 的关键字外，07-ffi.md 的四个绑定关键字也占名字，
# 因此这里一并列出；任何一级都不许把保留字当变量名/参数名/字段名。
# ---------------------------------------------------------------------------
KEYWORDS = frozenset((
    "lmb", "let", "var", "return", "break", "continue",
    "if", "else", "while", "for", "in", "match", "record",
    "and", "or", "not", "is", "null",
    "import", "export",
    "c_header", "c_link", "c_bind_func", "c_bind_value",
))

# 参数角色（07 §2）与返回角色（07 §3）的封闭集合。
PARAM_ROLES = frozenset(("int", "float", "str", "cstr", "value", "handle",
                         "out_bytes", "out_buf", "int_ptr", "float_ptr",
                         "rest"))
RETURN_ROLES = frozenset(("value", "int", "float", "str", "handle",
                          "handle!", "status", "bytes", "none"))

# c_bind_field 的读角色：标量字段 int/float，指针字段 handle，char[N] 字段 str。
FIELD_ROLES = frozenset(("int", "float", "handle", "str"))
# 写字段 / 写解引用目标只收标量：C 隐式转换到字段类型，不做宽度校验（07 §8.2）。
SCALAR_SET_ROLES = frozenset(("int", "float"))


# ---------------------------------------------------------------------------
# AST 节点
#
# 所有节点都带 (file, line, col)。file 是给人看的源码路径，报告位置用。
# 节点做成 dataclass，字段名尽量与 spec/04-interfaces.md §2 对齐。
# ---------------------------------------------------------------------------
@dataclass
class Node:
    file: str
    line: int
    col: int


# ---- 表达式 ---------------------------------------------------------------
@dataclass
class Int(Node):
    value: int


@dataclass
class Float(Node):
    value: float


@dataclass
class Str(Node):
    value: bytes


@dataclass
class Null(Node):
    pass


@dataclass
class Sym(Node):
    name: str


@dataclass
class Wild(Node):
    """match 的通配模式 `_`。不是合法名字，只在这里出现。"""


@dataclass
class Call(Node):
    callee: Node
    args: list


@dataclass
class Index(Node):
    recv: Node
    index: Node


@dataclass
class Field(Node):
    recv: Node
    name: str


@dataclass
class Unary(Node):
    op: str          # "-" / "~" / "not"
    x: Node


@dataclass
class Binary(Node):
    op: str
    l: Node
    r: Node


@dataclass
class Logical(Node):
    op: str          # "and" / "or"
    l: Node
    r: Node


@dataclass
class Compare(Node):
    op: str          # < <= > >= == != in "not in" is "is not"
    l: Node
    r: Node


@dataclass
class Block(Node):
    body: list       # [Stmt]


@dataclass
class If(Node):
    cond: Node
    then: Block
    els: object      # Block / If / 其它表达式 / None


@dataclass
class While(Node):
    cond: Node
    body: Block


@dataclass
class For(Node):
    mode: str        # "let" / "var"
    name: str
    iter: Node
    body: Block


@dataclass
class Arm:
    """match 的一个分支。pattern 只可能是 Int/Float/Str/Null/Wild。"""

    pattern: Node
    guard: object    # Node 或 None
    body: Node


@dataclass
class Match(Node):
    subject: Node
    arms: list       # [Arm]


@dataclass
class Param:
    """函数参数：模式（let/var）+ 名字。"""

    mode: str
    name: str
    line: int
    col: int


@dataclass
class Lambda(Node):
    params: list     # [Param]
    body: Block


@dataclass
class RecordField:
    name: str
    value: Node
    line: int
    col: int


@dataclass
class Record(Node):
    fields: list     # [RecordField]


@dataclass
class Array(Node):
    elements: list


@dataclass
class BindFunc(Node):
    symbol: bytes    # C 符号名
    params: list     # [str] 角色
    ret: str         # 返回角色，"handle!" 单独表示


@dataclass
class BindValue(Node):
    symbol: bytes
    ret: str


@dataclass
class BindField(Node):
    """c_bind_field(T, f, role)：1 参函数值，handle -> 字段值。"""
    ctype: str
    field: str
    role: str


@dataclass
class BindFieldSet(Node):
    """c_bind_field_set(T, f, role)：2 参函数值，(handle, 值) -> null。"""
    ctype: str
    field: str
    role: str


@dataclass
class BindDeref(Node):
    """c_bind_deref(T, role)：1 参函数值，handle -> *(T *)p。"""
    ctype: str
    role: str


@dataclass
class BindDerefSet(Node):
    """c_bind_deref_set(T, role)：2 参函数值，(handle, 值) -> null。"""
    ctype: str
    role: str


@dataclass
class BindAlloc(Node):
    """c_bind_alloc(T)：0 参函数值，arena 里分配 sizeof(T) 并清零。"""
    ctype: str


# 所有"带 <idx> 编号"的绑定形式（c_bind_value 除外，见 07 §8）。
BIND_FORMS = (BindFunc, BindField, BindFieldSet, BindDeref, BindDerefSet,
              BindAlloc)


@dataclass
class Import(Node):
    module: str      # 模块名（不含 .mud）


# ---- 语句 -----------------------------------------------------------------
@dataclass
class Let(Node):
    name: str
    value: Node


@dataclass
class Var(Node):
    name: str
    value: Node


@dataclass
class Assign(Node):
    target: Node     # Sym / Field / Index
    value: Node


@dataclass
class Return(Node):
    value: object    # Node 或 None


@dataclass
class Break(Node):
    pass


@dataclass
class Continue(Node):
    pass


@dataclass
class ExprStmt(Node):
    expr: Node
    semi: bool       # 有没有分号；块尾判断值是否保留就靠它


STMT_TYPES = (Let, Var, Assign, Return, Break, Continue, ExprStmt)


class ParseError(Exception):
    """语法错误。消息已经通过 messages.error 记账，这里只用来中止解析。"""


# ---------------------------------------------------------------------------
# 工具：给节点做浅拷贝的"常量折叠"用不上，直接构造。
# ---------------------------------------------------------------------------
def _mk(cls, tok, **kwargs):
    """用 token 的位置信息构造节点。"""
    return cls(file=tok.filename, line=tok.line, col=tok.col, **kwargs)


def _decode_ascii(parser, tok, what):
    """把 STR token 解成 ascii 文本；非 ascii 属于语法错误。"""
    try:
        return tok.value.decode("ascii")
    except UnicodeDecodeError:
        parser._error("%s must be ascii" % what, tok)


def _describe(tok):
    """把 token 描述成错误消息里好读的样子。"""
    if tok.kind == "EOF":
        return "end of file"
    if tok.kind == "STR":
        return "string literal"
    return "'%s'" % tok.display()


# 表达式/块的嵌套上限（stage1 的 parser.mud 用同一个数）。
NESTING_LIMIT = 200


class Parser:
    def __init__(self, tokens, filename, module_name=""):
        self.tokens = tokens
        self.filename = filename
        self.module_name = module_name
        self.pos = 0

        # 作用域栈：每项是"本层已绑定的名字集合"，只用于重复绑定检查。
        # 运行时查找仍按名字沿链走（01 §3.1）。
        self.scopes = [set()]

        self.depth = 0             # 表达式/块的嵌套深度（NESTING_LIMIT）
        self.loop_depth = 0        # break/continue 合法性
        self.lambda_depth = 0      # return 合法性
        self.import_ok = False     # 当前表达式是否处于"顶层 let 右侧"位置

    # ---------------------------------------------------------------- token 操作

    def _peek(self, offset=0):
        index = self.pos + offset
        if index >= len(self.tokens):
            return self.tokens[-1]
        return self.tokens[index]

    def _at_text(self, text):
        tok = self._peek()
        return tok.kind in ("IDENT", "OP", "PUNCT") and tok.text == text

    def _at_text_at(self, offset, text):
        tok = self._peek(offset)
        return tok.kind in ("IDENT", "OP", "PUNCT") and tok.text == text

    def _advance(self):
        tok = self._peek()
        if tok.kind != "EOF":
            self.pos += 1
        return tok

    def _error(self, msg, tok=None):
        tok = tok or self._peek()
        messages.error(msg, (tok.filename, tok.line, tok.col))
        raise ParseError(msg)

    def _expect_text(self, text, what=None):
        """必须吃掉指定的关键字/符号，否则报错。"""
        tok = self._peek()
        if tok.kind == "EOF" or tok.text != text:
            self._error("expected %s, got %s"
                        % (what or "'%s'" % text.decode(), _describe(tok)))
        return self._advance()

    def _expect_kind(self, kind, what):
        tok = self._peek()
        if tok.kind != kind:
            self._error("expected %s, got %s" % (what, _describe(tok)))
        return self._advance()

    def _expect_name(self, what="a name"):
        """吃一个合法名字：IDENT、不是保留字、不是 `_`。"""
        tok = self._peek()
        if tok.kind != "IDENT":
            self._error("expected %s, got %s" % (what, _describe(tok)))
        text = tok.text.decode("utf-8", "replace")
        if text in KEYWORDS:
            self._error("reserved keyword '%s' cannot be used as %s"
                        % (text, what), tok)
        if text == "_":
            self._error("'_' is only a wildcard pattern, not a name", tok)
        # 非 ASCII 标识符在 lexer 就该被拒；这里再兜一层，避免拼装 C 变量时炸。
        if not text.isascii():
            self._error("identifier must be ascii", tok)
        self._advance()
        return tok, text

    def _at_keyword(self, text):
        tok = self._peek()
        return tok.kind == "IDENT" and tok.text == text

    def _eat_text(self, text):
        if self._at_text(text):
            return self._advance()
        return None

    def _eat_punct(self, text):
        if self._at_text(text):
            return self._advance()
        return None

    # ---------------------------------------------------------------- 作用域

    def _push_scope(self):
        self.scopes.append(set())

    def _pop_scope(self):
        self.scopes.pop()

    def _declare(self, name, tok):
        """在当前作用域声明一个名字；同层重复是编译错误（00 §5）。"""
        if name in self.scopes[-1]:
            self._error("duplicate binding: %s" % name, tok)
        self.scopes[-1].add(name)

    # ---------------------------------------------------------------- 入口

    def parse_module(self):
        """解析一个模块：顶层语句序列（不包含 export/c_header/c_link）。"""
        stmts = []
        while self._peek().kind != "EOF":
            stmt = self._parse_statement(top_level=True)
            if stmt is not None:        # export / c_header / c_link 被消费掉
                stmts.append(stmt)
        self._check_int_literals(stmts)
        return stmts

    # ---------------------------------------------------------------- 语句

    def _parse_statement(self, top_level):
        tok = self._peek()
        text = tok.text if tok.kind == "IDENT" else b""

        if text == b"let":
            return self._parse_binding("let", top_level)
        if text == b"var":
            return self._parse_binding("var", top_level)
        if text == b"return":
            return self._parse_return()
        if text == b"break":
            return self._parse_break_continue(Break)
        if text == b"continue":
            return self._parse_break_continue(Continue)

        # 模块声明只在顶层；嵌套位置出现是好读的编译错误，不是"表达式"。
        if text in (b"export", b"c_header", b"c_link"):
            if not top_level:
                self._error("'%s' is only allowed at top level"
                            % text.decode(), tok)
            return self._parse_module_directive()

        # 其余：表达式语句，或 `target = value` 赋值。
        expr = self._parse_expr()
        if self._at_text(b"="):
            self._advance()
            self._check_assign_target(expr)
            value = self._parse_expr()
            self._eat_punct(b";")       # 赋值语句的分号可省（例子里有省略写法）
            return _mk(Assign, tok, target=expr, value=value)

        semi = bool(self._eat_punct(b";"))
        return _mk(ExprStmt, tok, expr=expr, semi=semi)

    def _parse_binding(self, mode, top_level):
        tok = self._advance()           # let / var
        name_tok, name = self._expect_name("a binding name")
        self._declare(name, name_tok)

        self._expect_text(b"=")
        # 顶层 let 的右侧才允许 import；lambda 体里会被重置为 False。
        saved = self.import_ok
        self.import_ok = bool(top_level) and mode == "let"
        try:
            value = self._parse_expr()
        finally:
            self.import_ok = saved
        self._expect_text(b";", "';' after binding")
        cls = Let if mode == "let" else Var
        return _mk(cls, tok, name=name, value=value)

    def _parse_return(self):
        tok = self._advance()
        if self.lambda_depth <= 0:
            self._error("return outside function", tok)
        # 没有返回值的写法：return; / return 后面直接 } 或文件尾。
        if self._peek().text in (b";", b"}") or self._peek().kind == "EOF":
            value = None
        else:
            value = self._parse_expr()
        self._eat_punct(b";")
        return _mk(Return, tok, value=value)

    def _parse_break_continue(self, cls):
        tok = self._advance()
        if self.loop_depth <= 0:
            self._error("%s outside loop" % tok.text.decode(), tok)
        self._eat_punct(b";")
        return _mk(cls, tok)

    def _parse_module_directive(self):
        """消费 export / c_header / c_link，但不产生 AST 节点（04 §2.2）。

        真正的校验在扫描期做：export 名必须在顶层绑定过、每模块恰好一条；
        c_header / c_link 收集成集合。这里只保证语法被正确跳过。
        """
        tok = self._advance()
        if tok.text == b"export":
            while True:
                if self._peek().kind == "IDENT":
                    self._expect_name("an exported name")
                else:
                    self._error("expected a name in export, got %s"
                                % _describe(self._peek()))
                if self._eat_text(b","):
                    if self._at_text(b";"):
                        break       # export a, b,; 末尾逗号可选
                    continue
                break
            self._expect_text(b";", "';' after export")
        else:
            self._expect_kind("STR", "a string literal")
            self._expect_text(b";", "';' after %s" % tok.text.decode())
        return None

    def _check_assign_target(self, target):
        """赋值目标是 `名字 ('.' 名字 | '[' expr ']')*`（00 §3 的 lvalue）。

        链必须从名字出发，也**不能以调用结尾**：`f().x = 1` 不合法。
        """
        if not isinstance(target, (Sym, Field, Index)):
            self._error("cannot assign to this expression", self._peek())
        node = target
        while isinstance(node, (Field, Index)):
            node = node.recv
        if not isinstance(node, Sym):
            self._error("assignment target must start with a name",
                        self._peek())

    # ---------------------------------------------------------------- 表达式

    def _enter_nesting(self):
        """递归下降的深度上限：超了报编译错误，而不是把 Python 栈打穿。

        stage1 的 parser.mud 用同一个常量与同一条消息，两边的诊断一致
        （含退 1；不加这条的话 Python 抛 RecursionError、C 版直接 SIGSEGV）。
        """
        self.depth += 1
        if self.depth > NESTING_LIMIT:
            self._error("nesting too deep", self._peek())

    def _parse_expr(self):
        self._enter_nesting()
        try:
            return self._parse_or()
        finally:
            self.depth -= 1

    def _parse_or(self):
        left = self._parse_and()
        while self._at_keyword(b"or"):
            tok = self._advance()
            right = self._parse_and()
            left = _mk(Logical, tok, op="or", l=left, r=right)
        return left

    def _parse_and(self):
        left = self._parse_not()
        while self._at_keyword(b"and"):
            tok = self._advance()
            right = self._parse_not()
            left = _mk(Logical, tok, op="and", l=left, r=right)
        return left

    def _parse_not(self):
        # not 比比较低一级、比 and 高一级（Python 语义，见模块说明）。
        if self._at_keyword(b"not"):
            tok = self._advance()
            x = self._parse_not()
            return _mk(Unary, tok, op="not", x=x)
        return self._parse_comparison()

    def _parse_comparison(self):
        left = self._parse_bitor()
        op = None
        tok = self._peek()
        if tok.kind == "OP" and tok.text in (b"<", b"<=", b">", b">=",
                                             b"==", b"!="):
            op = tok.text.decode()
            self._advance()
        elif tok.kind == "IDENT" and tok.text == b"in":
            op = "in"
            self._advance()
        elif tok.kind == "IDENT" and tok.text == b"is":
            op = "is"
            self._advance()
            if self._at_keyword(b"not"):
                self._advance()
                op = "is not"
        elif tok.kind == "IDENT" and tok.text == b"not" \
                and self._at_text_at(1, b"in"):
            # `x not in xs`
            self._advance()
            self._advance()
            op = "not in"

        if op is None:
            return left

        right = self._parse_bitor()
        node = _mk(Compare, tok, op=op, l=left, r=right)

        # 没有链式比较：`a < b < c` 是错误，写 `a < b and b < c`（00 §2）。
        nxt = self._peek()
        chained = ((nxt.kind == "OP" and nxt.text in
                    (b"<", b"<=", b">", b">=", b"==", b"!="))
                   or (nxt.kind == "IDENT" and nxt.text in
                       (b"in", b"is", b"not")))
        if chained:
            self._error("chained comparison is not allowed; "
                        "write it with 'and'", nxt)
        return node

    def _parse_bitor(self):
        left = self._parse_bitxor()
        while self._at_text(b"|"):
            tok = self._advance()
            left = _mk(Binary, tok, op="|", l=left,
                       r=self._parse_bitxor())
        return left

    def _parse_bitxor(self):
        left = self._parse_bitand()
        while self._at_text(b"^"):
            tok = self._advance()
            left = _mk(Binary, tok, op="^", l=left,
                       r=self._parse_bitand())
        return left

    def _parse_bitand(self):
        left = self._parse_shift()
        while self._at_text(b"&"):
            tok = self._advance()
            left = _mk(Binary, tok, op="&", l=left,
                       r=self._parse_shift())
        return left

    def _parse_shift(self):
        left = self._parse_add()
        while self._at_text(b"<<") or self._at_text(b">>"):
            tok = self._advance()
            left = _mk(Binary, tok, op=tok.text.decode(), l=left,
                       r=self._parse_add())
        return left

    def _parse_add(self):
        left = self._parse_mul()
        while self._at_text(b"+") or self._at_text(b"-"):
            tok = self._advance()
            left = _mk(Binary, tok, op=tok.text.decode(), l=left,
                       r=self._parse_mul())
        return left

    def _parse_mul(self):
        left = self._parse_unary()
        while (self._at_text(b"*") or self._at_text(b"/")
               or self._at_text(b"%")):
            tok = self._advance()
            left = _mk(Binary, tok, op=tok.text.decode(), l=left,
                       r=self._parse_unary())
        return left

    def _parse_unary(self):
        tok = self._peek()
        if tok.kind == "OP" and tok.text in (b"-", b"~"):
            op = tok.text.decode()
            self._advance()
            x = self._parse_unary()
            # 负号并入整数字面量：`-5` 折叠成 Int(-5)，这样 92…08 这种
            # 绝对值超出 INT_MAX 的写法也能表示 INT_MIN（01 §7.1）。
            if op == "-" and isinstance(x, Int) and x.value <= 2 ** 63:
                return Int(file=tok.filename, line=tok.line, col=tok.col,
                           value=-x.value)
            return _mk(Unary, tok, op=op, x=x)
        return self._parse_postfix()

    def _parse_postfix(self):
        node = self._parse_primary()
        while True:
            tok = self._peek()
            if tok.text == b"(":
                self._advance()
                args = self._parse_arguments()
                node = _mk(Call, tok, callee=node, args=args)
            elif tok.text == b"[":
                self._advance()
                index = self._parse_expr()
                self._expect_text(b"]", "']'")
                node = _mk(Index, tok, recv=node, index=index)
            elif tok.text == b".":
                self._advance()
                name_tok, name = self._expect_name("a field name")
                node = _mk(Field, name_tok, recv=node, name=name)
            else:
                break
        return node

    def _parse_arguments(self):
        """调用实参：`( expr, expr )`。这里不允许末尾逗号（00 §3 未开这个口）。"""
        args = []
        if self._eat_text(b")"):
            return args
        while True:
            args.append(self._parse_expr())
            if self._eat_text(b","):
                continue
            self._expect_text(b")", "')' or ','")
            return args

    def _parse_primary(self):
        tok = self._peek()

        if tok.kind == "INT":
            self._advance()
            return _mk(Int, tok, value=tok.value)
        if tok.kind == "FLOAT":
            self._advance()
            return _mk(Float, tok, value=tok.value)
        if tok.kind == "STR":
            self._advance()
            return _mk(Str, tok, value=tok.value)

        if tok.kind == "IDENT":
            text = tok.text

            # null
            if text == b"null":
                self._advance()
                return _mk(Null, tok)

            # 控制流表达式
            if text == b"if":
                return self._parse_if()
            if text == b"while":
                return self._parse_while()
            if text == b"for":
                return self._parse_for()
            if text == b"match":
                return self._parse_match()
            if text == b"record":
                return self._parse_record()
            if text == b"lmb":
                return self._parse_lambda()

            # FFI 绑定表达式
            if text == b"c_bind_func":
                return self._parse_c_bind_func()
            if text == b"c_bind_value":
                return self._parse_c_bind_value()
            if text == b"c_bind_field":
                return self._parse_c_bind_field(BindField, "c_bind_field")
            if text == b"c_bind_field_set":
                return self._parse_c_bind_field(BindFieldSet,
                                                "c_bind_field_set")
            if text == b"c_bind_deref":
                return self._parse_c_bind_deref(BindDeref, "c_bind_deref")
            if text == b"c_bind_deref_set":
                return self._parse_c_bind_deref(BindDerefSet,
                                                "c_bind_deref_set")
            if text == b"c_bind_alloc":
                return self._parse_c_bind_alloc()

            # import 表达式（位置受限）
            if text == b"import":
                if not self.import_ok:
                    self._error("import is only allowed in a top-level "
                                "'let x = import(\"m\")'", tok)
                self._advance()
                self._expect_text(b"(")
                module_tok = self._expect_kind("STR", "a module name string")
                self._expect_text(b")")
                module = module_tok.value.decode("utf-8", "replace")
                return _mk(Import, tok, module=module)

            # 其它保留字不能当表达式
            decoded = text.decode("utf-8", "replace")
            if decoded == "_":
                self._error("'_' is only a wildcard pattern, not an expression",
                            tok)
            if decoded in KEYWORDS:
                self._error("expected expression, got keyword '%s'"
                            % decoded, tok)

            self._advance()
            return _mk(Sym, tok, name=decoded)

        # 分组、块、数组
        if tok.text == b"(":
            self._advance()
            inner = self._parse_expr()
            self._expect_text(b")", "')'")
            return inner
        if tok.text == b"{":
            return self._parse_block_as_expr()
        if tok.text == b"[":
            return self._parse_array()

        self._error("expected expression, got %s" % _describe(tok))

    # ---------------------------------------------------------------- 各表达式

    def _parse_if(self):
        tok = self._advance()
        cond = self._parse_expr()
        then = self._parse_block()
        els = None
        if self._at_keyword(b"else"):
            self._advance()
            if self._at_text(b"{"):
                els = self._parse_block()
            else:
                # else if 就是 else 后接一个 if 表达式（00 §3）。
                els = self._parse_expr()
        return _mk(If, tok, cond=cond, then=then, els=els)

    def _parse_while(self):
        tok = self._advance()
        cond = self._parse_expr()
        self.loop_depth += 1
        try:
            body = self._parse_block()
        finally:
            self.loop_depth -= 1
        return _mk(While, tok, cond=cond, body=body)

    def _parse_for(self):
        tok = self._advance()
        mode_tok = self._peek()
        if mode_tok.kind == "IDENT" and mode_tok.text in (b"let", b"var"):
            mode = mode_tok.text.decode()
            self._advance()
        else:
            self._error("for needs 'let' or 'var' before the loop variable",
                        mode_tok)
        name_tok, name = self._expect_name("a loop variable name")
        self._expect_text(b"in", "'in' after the loop variable")
        iter_expr = self._parse_expr()

        # 循环变量只在循环体里可见，每轮新建（01 §4.2）。循环体自己还是一个
        # 块，所以再开一层作用域——体里可以合法遮蔽循环变量。
        self._push_scope()
        self._declare(name, name_tok)
        self.loop_depth += 1
        try:
            # 循环变量与循环体局部名共享一个块（09 §5.8 的模板）。
            body = self._parse_block(push_scope=False)
        finally:
            self.loop_depth -= 1
            self._pop_scope()
        return _mk(For, tok, mode=mode, name=name, iter=iter_expr, body=body)

    def _parse_match(self):
        tok = self._advance()
        subject = self._parse_expr()
        self._expect_text(b"{", "'{' after match subject")
        arms = []
        unreachable_after_wild = False
        while not self._at_text(b"}"):
            if self._peek().kind == "EOF":
                self._error("unterminated match block")
            pattern = self._parse_pattern()
            if unreachable_after_wild:
                # `_` 之后的分支永远到不了（01 §4.3：不报错，给 warning）。
                messages.warning("unreachable match arm after '_'",
                                 (pattern.file, pattern.line, pattern.col))
                unreachable_after_wild = False
            guard = None
            if self._at_keyword(b"if"):
                self._advance()
                guard = self._parse_expr()
            self._expect_text(b"->", "'->' after match pattern")
            body = self._parse_expr()
            arms.append(Arm(pattern=pattern, guard=guard, body=body))
            # 只有"无守卫的 _" 才让后面的分支必然不可达；`_ if g` 的守卫
            # 可能为假，后面的分支仍然可达。
            if isinstance(pattern, Wild) and guard is None:
                unreachable_after_wild = True
            self._eat_text(b",")        # 分支末尾逗号可选
        self._expect_text(b"}")
        if not arms:
            self._error("match needs at least one arm", tok)
        return _mk(Match, tok, subject=subject, arms=arms)

    def _parse_pattern(self):
        """模式只有三种：字面量、null、`_`（01 §4.3）。"""
        tok = self._peek()
        if tok.kind == "INT":
            self._advance()
            return _mk(Int, tok, value=tok.value)
        if tok.kind == "FLOAT":
            self._advance()
            return _mk(Float, tok, value=tok.value)
        if tok.kind == "STR":
            self._advance()
            return _mk(Str, tok, value=tok.value)
        if tok.text == b"-" and self._peek(1).kind in ("INT", "FLOAT"):
            # 负数字面量模式：`-1 -> ...`
            minus = self._advance()
            num = self._advance()
            if num.kind == "INT":
                return _mk(Int, minus, value=-num.value)
            return _mk(Float, minus, value=-num.value)
        if tok.kind == "IDENT" and tok.text == b"null":
            self._advance()
            return _mk(Null, tok)
        if tok.kind == "IDENT" and tok.text == b"_":
            self._advance()
            return _mk(Wild, tok)
        if tok.kind == "IDENT":
            self._error("match patterns are literals, null or '_'; "
                        "a name cannot introduce a binding", tok)
        self._error("invalid match pattern: %s" % _describe(tok))

    def _parse_record(self):
        tok = self._advance()           # record
        self._expect_text(b"[", "'[' after record")
        fields = []
        seen = set()
        while not self._at_text(b"]"):
            if self._peek().kind == "EOF":
                self._error("unterminated record literal")
            name_tok, name = self._expect_name("a record field name")
            if name in seen:
                self._error("duplicate field: %s" % name, name_tok)
            seen.add(name)
            self._expect_text(b":", "':' after field name")
            value = self._parse_expr()
            fields.append(RecordField(name=name, value=value,
                                      line=name_tok.line, col=name_tok.col))
            if not self._eat_text(b","):
                break
        self._expect_text(b"]", "']'")
        return _mk(Record, tok, fields=fields)

    def _parse_array(self):
        tok = self._advance()           # [
        elements = []
        while not self._at_text(b"]"):
            if self._peek().kind == "EOF":
                self._error("unterminated array literal")
            elements.append(self._parse_expr())
            if not self._eat_text(b","):
                break
        self._expect_text(b"]", "']'")
        return _mk(Array, tok, elements=elements)

    def _parse_lambda(self):
        tok = self._advance()           # lmb
        self._expect_text(b"(", "'(' after lmb")
        params = []
        seen = set()
        if not self._eat_text(b")"):
            while True:
                mode_tok = self._peek()
                if mode_tok.kind == "IDENT" and mode_tok.text in (b"let",
                                                                  b"var"):
                    mode = mode_tok.text.decode()
                    self._advance()
                else:
                    self._error("parameter needs 'let' or 'var' before "
                                "its name", mode_tok)
                name_tok, name = self._expect_name("a parameter name")
                if name in seen:
                    self._error("duplicate parameter: %s" % name, name_tok)
                seen.add(name)
                params.append(Param(mode=mode, name=name,
                                    line=name_tok.line, col=name_tok.col))
                if self._eat_text(b","):
                    continue
                self._expect_text(b")", "')' or ','")
                break

        # 函数体是块：参数在新帧里，块再开一层作用域。
        self._push_scope()
        for param in params:
            self._declare(param.name,
                          _FakeTok(self.filename, param.line, param.col))
        self.lambda_depth += 1
        saved_import = self.import_ok
        self.import_ok = False
        try:
            # 参数与函数体局部名在同一个块里（09 §2：函数体本身是一个块）。
            body = self._parse_block(push_scope=False)
        finally:
            self.import_ok = saved_import
            self.lambda_depth -= 1
            self._pop_scope()
        return _mk(Lambda, tok, params=params, body=body)

    # ---------------------------------------------------------------- 绑定表达式

    def _parse_c_bind_func(self):
        tok = self._advance()
        self._expect_text(b"(")
        symbol_tok = self._expect_kind("STR", "a C symbol string")
        self._expect_text(b",")
        self._expect_text(b"[", "'[' before parameter roles")
        params = []
        if not self._eat_text(b"]"):
            while True:
                role_tok = self._expect_kind("IDENT", "a parameter role")
                role = role_tok.text.decode("utf-8", "replace")
                if role not in PARAM_ROLES:
                    self._error("unknown parameter role '%s'" % role, role_tok)
                params.append(role)
                if self._eat_text(b","):
                    continue
                self._expect_text(b"]", "']' or ','")
                break
        self._expect_text(b",")
        ret = self._parse_return_role(after_value=False)
        self._expect_text(b")")
        self._validate_bind_func(tok, symbol_tok, params, ret)
        return _mk(BindFunc, tok, symbol=symbol_tok.value, params=params,
                   ret=ret)

    def _parse_c_bind_value(self):
        tok = self._advance()
        self._expect_text(b"(")
        symbol_tok = self._expect_kind("STR", "a C symbol string")
        self._expect_text(b",")
        ret = self._parse_return_role(after_value=True)
        self._expect_text(b")")
        self._check_c_symbol(symbol_tok)
        return _mk(BindValue, tok, symbol=symbol_tok.value, ret=ret)

    def _parse_c_bind_field(self, node_class, what):
        """`c_bind_field(T, f, role)` / `c_bind_field_set(T, f, role)`。"""
        tok = self._advance()
        self._expect_text(b"(")
        type_tok = self._expect_kind("STR", "a C type name string")
        self._expect_text(b",")
        field_tok = self._expect_kind("STR", "a C field name string")
        self._expect_text(b",")
        role_tok = self._expect_kind("IDENT", "a field role")
        role = role_tok.text.decode("utf-8", "replace")
        allowed = FIELD_ROLES if node_class is BindField else SCALAR_SET_ROLES
        if role not in allowed:
            self._error("unknown %s role '%s'" % (what, role), role_tok)
        self._expect_text(b")")
        ctype = self._check_c_type(type_tok)
        field = self._check_c_field(field_tok)
        return _mk(node_class, tok, ctype=ctype, field=field, role=role)

    def _parse_c_bind_deref(self, node_class, what):
        """`c_bind_deref(T, role)` / `c_bind_deref_set(T, role)`。"""
        tok = self._advance()
        self._expect_text(b"(")
        type_tok = self._expect_kind("STR", "a C type name string")
        self._expect_text(b",")
        role_tok = self._expect_kind("IDENT", "a deref role")
        role = role_tok.text.decode("utf-8", "replace")
        if role not in SCALAR_SET_ROLES:
            self._error("unknown %s role '%s'" % (what, role), role_tok)
        self._expect_text(b")")
        ctype = self._check_c_type(type_tok)
        return _mk(node_class, tok, ctype=ctype, role=role)

    def _parse_c_bind_alloc(self):
        """`c_bind_alloc(T)`：0 参函数值。"""
        tok = self._advance()
        self._expect_text(b"(")
        type_tok = self._expect_kind("STR", "a C type name string")
        self._expect_text(b")")
        ctype = self._check_c_type(type_tok)
        return _mk(BindAlloc, tok, ctype=ctype)

    def _check_c_type(self, type_tok):
        """类型名原样拼进生成的 C（07 §4.1），只允许字母/数字/下划线/空格。"""
        text = _decode_ascii(self, type_tok, "C type name")
        if not text or not (text[0].isalpha() or text[0] == "_") \
                or not all(ch.isalnum() or ch in "_ " for ch in text):
            self._error("C type name must be letters, digits, '_' or space: %r"
                        % text, type_tok)
        return text

    def _check_c_field(self, field_tok):
        """字段名必须是 C 标识符（07 §8.2 原样拼进去）。"""
        text = _decode_ascii(self, field_tok, "C field name")
        if not text or not (text[0].isalpha() or text[0] == "_") \
                or not all(ch.isalnum() or ch == "_" for ch in text):
            self._error("C field name is not a valid identifier: %r" % text,
                        field_tok)
        return text

    def _parse_return_role(self, after_value):
        """返回角色：value/int/float/str/handle/handle!/(status/bytes/none)。"""
        tok = self._expect_kind("IDENT", "a return role")
        role = tok.text.decode("utf-8", "replace")
        if role == "handle" and self._at_text(b"!"):
            self._advance()
            role = "handle!"
        if role not in RETURN_ROLES:
            self._error("unknown return role '%s'" % role, tok)
        if after_value and role in ("status", "bytes", "none"):
            self._error("c_bind_value cannot use return role '%s'" % role, tok)
        return role

    def _validate_bind_func(self, tok, symbol_tok, params, ret):
        """检查角色组合的硬规则（07 §2、§3）。"""
        self._check_c_symbol(symbol_tok)
        if params.count("out_bytes") > 1:
            self._error("at most one out_bytes parameter", symbol_tok)
        if params.count("out_buf") > 1:
            self._error("at most one out_buf parameter", symbol_tok)
        if "out_bytes" in params and "out_buf" in params:
            self._error("out_bytes and out_buf cannot be combined", symbol_tok)
        if "rest" in params and params[-1] != "rest":
            self._error("rest must be the last parameter", symbol_tok)
        if params.count("rest") > 1:
            self._error("at most one rest parameter", symbol_tok)
        if ret == "bytes" and "out_bytes" not in params \
                and "out_buf" not in params:
            self._error("return role bytes needs an out_bytes or out_buf "
                        "parameter", symbol_tok)

    def _check_c_symbol(self, symbol_tok):
        """C 符号必须是普通 C 标识符，生成 glue 时直接当函数名用。"""
        raw = symbol_tok.value
        try:
            text = raw.decode("ascii")
        except UnicodeDecodeError:
            self._error("C symbol must be ascii", symbol_tok)
        if not text or not (text[0].isalpha() or text[0] == "_") \
                or not all(ch.isalnum() or ch == "_" for ch in text):
            self._error("C symbol is not a valid identifier: %s" % text,
                        symbol_tok)

    # ---------------------------------------------------------------- 块

    def _parse_block(self, push_scope=True):
        """`{ statement* }`。返回 Block。"""
        tok = self._expect_text(b"{", "'{'")
        self._enter_nesting()
        if push_scope:
            self._push_scope()
        try:
            body = []
            while not self._at_text(b"}"):
                if self._peek().kind == "EOF":
                    self._error("unterminated block", tok)
                statement = self._parse_statement(top_level=False)
                if statement is not None:
                    body.append(statement)
            self._expect_text(b"}")
        finally:
            if push_scope:
                self._pop_scope()
            self.depth -= 1
        return _mk(Block, tok, body=body)

    def _parse_block_as_expr(self):
        return self._parse_block()

    # ---------------------------------------------------------------- 常量检查

    def _check_int_literals(self, stmts):
        """整数字面量必须落在 [INT_MIN, INT_MAX]（01 §7.1，十进制/十六进制同一条）。

        解析阶段允许 Int(2^63) 短暂存在，好让一元减号折叠出 INT_MIN；
        这里统一走一遍 AST，把仍然越界的字面量报出来。
        """
        for node in _walk_statements(stmts):
            if isinstance(node, Int) and not (INT_MIN <= node.value <= INT_MAX):
                messages.error("integer literal out of range",
                               (node.file, node.line, node.col))
                raise ParseError("integer literal out of range")


class _FakeTok:
    """给 _declare 用的位置载体：参数名不在 token 流里可重放。"""

    def __init__(self, filename, line, col):
        self.filename = filename
        self.line = line
        self.col = col


# ---------------------------------------------------------------------------
# AST 遍历
# ---------------------------------------------------------------------------
def _walk(node):
    """深度优先产出 AST 里所有节点（含语句）。

    用 dataclasses.fields 反射子节点，而不是维护一张"哪个字段是子节点"的
    手工表：以后加节点不会漏。
    """
    if isinstance(node, list):
        for item in node:
            yield from _walk(item)
        return
    if not is_dataclass(node):
        return
    if hasattr(node, "line") and hasattr(node, "col"):
        yield node
    for field_info in fields(node):
        value = getattr(node, field_info.name)
        if is_dataclass(value) or isinstance(value, list):
            yield from _walk(value)


def _walk_statements(stmts):
    for stmt in stmts:
        yield from _walk(stmt)


# ---------------------------------------------------------------------------
# -ast 输出（spec/04-interfaces.md §5：与源码同形的紧凑形式，一条语句一行）
# ---------------------------------------------------------------------------
_PREC_OR = 1
_PREC_AND = 2
_PREC_NOT = 3
_PREC_CMP = 4
_PREC_BITOR = 5
_PREC_BITXOR = 6
_PREC_BITAND = 7
_PREC_SHIFT = 8
_PREC_ADD = 9
_PREC_MUL = 10
_PREC_UNARY = 11
_PREC_POSTFIX = 12
_PREC_PRIMARY = 13

_BINARY_PREC = {
    "|": _PREC_BITOR, "^": _PREC_BITXOR, "&": _PREC_BITAND,
    "<<": _PREC_SHIFT, ">>": _PREC_SHIFT,
    "+": _PREC_ADD, "-": _PREC_ADD,
    "*": _PREC_MUL, "/": _PREC_MUL, "%": _PREC_MUL,
}


def escape_bytes(data):
    """把字节串写成可读的源码字面量（反引号内，含转义）。"""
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
        elif b == 0x00:
            out.append("\\0")
        elif 0x20 <= b <= 0x7E:
            out.append(chr(b))
        else:
            out.append("\\x%02x" % b)
    out.append('"')
    return "".join(out)


def _fmt(node, parent_prec=0):
    """返回 (文本, 该节点的优先级)。"""
    if isinstance(node, Int):
        return str(node.value), _PREC_PRIMARY
    if isinstance(node, Float):
        # 04 §5.1：调试输出用 %.17g 并补 ".0"（不是 Python repr 的最短往返）。
        return debug_float(node.value), _PREC_PRIMARY
    if isinstance(node, Str):
        return escape_bytes(node.value), _PREC_PRIMARY
    if isinstance(node, Null):
        return "null", _PREC_PRIMARY
    if isinstance(node, Sym):
        return node.name, _PREC_PRIMARY
    if isinstance(node, Wild):
        return "_", _PREC_PRIMARY
    if isinstance(node, Call):
        callee, _ = _fmt(node.callee, _PREC_POSTFIX)
        args = ", ".join(_fmt(a)[0] for a in node.args)
        return "%s(%s)" % (callee, args), _PREC_POSTFIX
    if isinstance(node, Index):
        recv, _ = _fmt(node.recv, _PREC_POSTFIX)
        return "%s[%s]" % (recv, _fmt(node.index)[0]), _PREC_POSTFIX
    if isinstance(node, Field):
        recv, _ = _fmt(node.recv, _PREC_POSTFIX)
        return "%s.%s" % (recv, node.name), _PREC_POSTFIX
    if isinstance(node, Unary):
        if node.op == "not":
            return "not %s" % _fmt(node.x, _PREC_NOT)[0], _PREC_NOT
        return "%s%s" % (node.op, _fmt(node.x, _PREC_UNARY)[0]), _PREC_UNARY
    if isinstance(node, Binary):
        prec = _BINARY_PREC[node.op]
        left, _ = _fmt(node.l, prec)
        right, _ = _fmt(node.r, prec + 1)
        return "%s %s %s" % (left, node.op, right), prec
    if isinstance(node, Logical):
        prec = _PREC_OR if node.op == "or" else _PREC_AND
        left, _ = _fmt(node.l, prec)
        right, _ = _fmt(node.r, prec + 1)
        return "%s %s %s" % (left, node.op, right), prec
    if isinstance(node, Compare):
        left, _ = _fmt(node.l, _PREC_CMP)
        right, _ = _fmt(node.r, _PREC_CMP + 1)
        return "%s %s %s" % (left, node.op, right), _PREC_CMP
    if isinstance(node, Block):
        return "{ %s }" % _join_stmts(node.body), _PREC_PRIMARY
    if isinstance(node, If):
        text = "if %s %s" % (_fmt(node.cond, _PREC_NOT)[0],
                             _fmt(node.then)[0])
        if node.els is not None:
            text += " else %s" % _fmt(node.els)[0]
        return text, _PREC_PRIMARY
    if isinstance(node, While):
        return "while %s %s" % (_fmt(node.cond, _PREC_NOT)[0],
                                _fmt(node.body)[0]), _PREC_PRIMARY
    if isinstance(node, For):
        return "for %s %s in %s %s" % (
            node.mode, node.name, _fmt(node.iter, _PREC_NOT)[0],
            _fmt(node.body)[0]), _PREC_PRIMARY
    if isinstance(node, Match):
        arms = ", ".join(_fmt_arm(arm) for arm in node.arms)
        return "match %s { %s }" % (_fmt(node.subject)[0], arms), _PREC_PRIMARY
    if isinstance(node, Lambda):
        params = ", ".join("%s %s" % (p.mode, p.name) for p in node.params)
        return "lmb (%s) %s" % (params, _fmt(node.body)[0]), _PREC_PRIMARY
    if isinstance(node, Record):
        fields = ", ".join("%s: %s" % (f.name, _fmt(f.value)[0])
                           for f in node.fields)
        return "record[ %s ]" % fields, _PREC_PRIMARY
    if isinstance(node, Array):
        return "[%s]" % ", ".join(_fmt(e)[0] for e in node.elements), \
            _PREC_PRIMARY
    if isinstance(node, BindFunc):
        roles = ", ".join(node.params)
        return 'c_bind_func("%s", [%s], %s)' % (
            node.symbol.decode("utf-8", "replace"), roles, node.ret), \
            _PREC_PRIMARY
    if isinstance(node, BindValue):
        return 'c_bind_value("%s", %s)' % (
            node.symbol.decode("utf-8", "replace"), node.ret), _PREC_PRIMARY
    if isinstance(node, BindField):
        return 'c_bind_field("%s", "%s", %s)' % (
            node.ctype, node.field, node.role), _PREC_PRIMARY
    if isinstance(node, BindFieldSet):
        return 'c_bind_field_set("%s", "%s", %s)' % (
            node.ctype, node.field, node.role), _PREC_PRIMARY
    if isinstance(node, BindDeref):
        return 'c_bind_deref("%s", %s)' % (node.ctype, node.role), \
            _PREC_PRIMARY
    if isinstance(node, BindDerefSet):
        return 'c_bind_deref_set("%s", %s)' % (node.ctype, node.role), \
            _PREC_PRIMARY
    if isinstance(node, BindAlloc):
        return 'c_bind_alloc("%s")' % node.ctype, _PREC_PRIMARY
    if isinstance(node, Import):
        return 'import("%s")' % node.module, _PREC_PRIMARY
    raise TypeError("cannot format AST node %r" % (node,))


def _fmt_arm(arm):
    text = _fmt(arm.pattern)[0]
    if arm.guard is not None:
        text += " if " + _fmt(arm.guard)[0]
    return text + " -> " + _fmt(arm.body)[0]


def _fmt_stmt(stmt):
    if isinstance(stmt, Let):
        return "let %s = %s;" % (stmt.name, _fmt(stmt.value)[0])
    if isinstance(stmt, Var):
        return "var %s = %s;" % (stmt.name, _fmt(stmt.value)[0])
    if isinstance(stmt, Assign):
        return "%s = %s;" % (_fmt(stmt.target, _PREC_POSTFIX)[0],
                             _fmt(stmt.value)[0])
    if isinstance(stmt, Return):
        if stmt.value is None:
            return "return;"
        return "return %s;" % _fmt(stmt.value)[0]
    if isinstance(stmt, Break):
        return "break;"
    if isinstance(stmt, Continue):
        return "continue;"
    if isinstance(stmt, ExprStmt):
        return _fmt(stmt.expr)[0] + (";" if stmt.semi else "")
    raise TypeError("cannot format statement %r" % (stmt,))


def _join_stmts(stmts):
    return " ".join(_fmt_stmt(s) for s in stmts)


def format_ast(stmts):
    """-ast 的正式输出：每个顶层语句一行。"""
    return "\n".join(_fmt_stmt(s) for s in stmts) + ("\n" if stmts else "")


# ---------------------------------------------------------------------------
# 模块级入口（spec/04-interfaces.md §3）
# ---------------------------------------------------------------------------
def parse(tokens, filename, module_name=""):
    """解析一个模块的 token 序列，返回顶层语句列表。

    语法错误通过 messages.error 记账后抛 ParseError；调用方检查计数并
    决定是否继续（04 §6）。
    """
    return Parser(tokens, filename, module_name).parse_module()
