# -*- coding: utf-8 -*-
"""modules - 扫描期：模块名解析、顶层扫描、依赖图、入口确定（spec/08-modules.md）。

为什么需要"扫描期"
------------------

`import` 只允许出现在顶层 `let x = import("m")` 里（08 §4），这条限制换来
一个很便宜的扫描期：只看顶层 token 的形状就能build出模块摘要与依赖图，
**不必解析任何函数体**。解析期再逐模块 parse，各出独立 AST。

扫描期要确定的东西（08 §6）：

* 导出名集合（`export a, b;`，每模块至多一条）
* 依赖模块名列表（顶层 `let x = import("m");`）
* `c_header` / `c_link` 集合（对所有可达模块取并集，生成时用）
* 入口模块：可达模块里**唯一导出 `main` 的那个**（01 §1）

错误一律通过 messages.error 记账，然后抛 ScanError 中止本阶段；退出码由
nblc.py 决定（04 §6）。
"""

import os
from dataclasses import dataclass, field

import lexer
import messages
from parser import (Let, Var, Lambda, Import, BindFunc, BindValue, Field, Sym,
                    is_dataclass, fields as dataclass_fields)


class ScanError(Exception):
    """扫描期错误：消息已记账，只用来中止。"""


# ---------------------------------------------------------------------------
# 一个模块的摘要
# ---------------------------------------------------------------------------
@dataclass
class ModuleInfo:
    name: str                 # 模块名（入口文件用文件名去扩展名）
    path: str                 # 绝对路径（已规范化）
    display: str              # 给人看/写进错误消息的路径
    file_id: int
    tokens: list = field(default_factory=list)

    exports: list = field(default_factory=list)
    export_names_with_loc: list = field(default_factory=list)
    export_loc: object = None             # 第一条 export 的位置
    has_export: bool = False
    deps: list = field(default_factory=list)          # 依赖的模块名（源码序）
    dep_locs: dict = field(default_factory=dict)      # 模块名 -> 位置
    headers: list = field(default_factory=list)
    links: list = field(default_factory=list)
    top_bindings: list = field(default_factory=list)  # 顶层绑定名（源码序）

    has_c_forms: bool = False             # 是否出现 c_* 形式（决定是否绑定模块）
    stmts: list = field(default_factory=list)         # 解析期的顶层语句
    import_bindings: dict = field(default_factory=dict)  # 本地名 -> 模块名
    dep_infos: dict = field(default_factory=dict)     # 依赖名 -> ModuleInfo
    alias_names: list = field(default_factory=list)   # 同一文件被多个名字 import
    index: int = 0                        # 生成代码时的模块编号


# ---------------------------------------------------------------------------
# 路径显示与文件读取
# ---------------------------------------------------------------------------
def display_path(path):
    """把物理路径压成相对当前目录、'/' 分隔的形式（只用于 I/O 错误消息）。"""
    try:
        rel = os.path.relpath(os.path.abspath(path), os.getcwd())
    except ValueError:
        rel = os.path.abspath(path)
    return rel.replace(os.sep, "/")


def _entry_module_name(path):
    """入口文件 → 模块名（用于文件表与 nb_mod_* 命名，必须能拼成 C 标识符）。"""
    stem = os.path.splitext(os.path.basename(path))[0]
    name = "".join(ch if ch in _MODULE_CHARS else "_" for ch in stem)
    if not name:
        name = "entry"
    if name[0].isdigit():
        name = "m_" + name
    return name


def _read_source(path):
    """读源文件为 bytes；失败报 error 并抛 ScanError。"""
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as exc:
        messages.error("cannot read '%s': %s"
                       % (display_path(path), exc.strerror or exc))
        raise ScanError(str(exc))


# ---------------------------------------------------------------------------
# 搜索路径
# ---------------------------------------------------------------------------
def build_search_path(entry_path, extra_dirs, environ=None):
    """构造模块搜索目录列表（04 §8、08 §1）。

    顺序（先命中者胜）：`-I` 给的目录 → 入口文件所在目录 →
    `<入口目录>/lib` → NBLANG_PATH（':' 分隔；Windows 同时认 ';'）。
    """
    environ = os.environ if environ is None else environ
    entry_dir = os.path.dirname(os.path.abspath(entry_path)) or "."
    dirs = list(extra_dirs)
    dirs.append(entry_dir)
    dirs.append(os.path.join(entry_dir, "lib"))

    raw = environ.get("NBLANG_PATH", "")
    if raw:
        for part in raw.replace(";", os.pathsep).split(os.pathsep):
            if part:
                dirs.append(part)

    seen = set()
    result = []
    for d in dirs:
        key = os.path.normcase(os.path.abspath(d))
        if key not in seen:
            seen.add(key)
            result.append(os.path.abspath(d))
    return result


_MODULE_CHARS = frozenset(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")


def _invalid_module_name(name):
    """模块名字符集（08 §1）：[A-Za-z0-9_] 与作为分隔的 '/'。

    不得以 '/' 开头或结尾、不得有连续 '//'、不得含 '.'，因此没有需要规范化
    的路径段。
    """
    if not name or name.startswith("/") or name.endswith("/") or "//" in name:
        return True
    for ch in name:
        if ch == "/":
            continue
        if ch not in _MODULE_CHARS:
            return True
    return False


def resolve_module(name, search_paths):
    """按搜索路径把模块名解析成文件路径；找不到返回 None。"""
    for directory in search_paths:
        candidate = os.path.join(directory, *name.split("/")) + ".mud"
        if os.path.isfile(candidate):
            return os.path.abspath(candidate)
    return None


# ---------------------------------------------------------------------------
# 顶层扫描
# ---------------------------------------------------------------------------
def _tok_text(tok):
    return tok.text if tok.kind in ("IDENT", "OP", "PUNCT") else b""


def _is(tok, text):
    return _tok_text(tok) == text


def scan_top_level(info, source):
    """只看顶层（括号深度 0）的 token，填 info 的摘要字段。

    这里不解析表达式，只匹配几种固定形状：

        export NAME (, NAME)* ','? ';'
        c_header STR ';'
        c_link   STR ';'
        let NAME = import ( STR ) ';'

    顺带记录顶层 `let`/`var` 的名字，供 export 校验。
    """
    tokens = info.tokens
    depth = 0
    index = 0
    at_statement_start = True
    total = len(tokens)

    while index < total:
        tok = tokens[index]
        if tok.kind == "EOF":
            break

        # 深度跟踪：顶层语句内部出现的括号/方括号/花括号都算"进去"。
        if tok.kind == "PUNCT" and tok.text in (b"(", b"[", b"{"):
            depth += 1
            at_statement_start = False
            index += 1
            continue
        if tok.kind == "PUNCT" and tok.text in (b")", b"]", b"}"):
            depth -= 1
            if depth < 0:
                # 括号不配对属于语法错误，交给解析期报更准确的消息。
                depth = 0
            if depth == 0 and tok.text == b"}":
                # 顶层语句以 `}` 结尾时（例如 `let f = lmb(){…}` 后面漏了
                # 分号），下一个 token 是新语句的开始。
                at_statement_start = True
            index += 1
            continue

        text = _tok_text(tok)

        # 记录"这个模块用了 c_* 形式"，决定它是不是绑定模块。
        if text in (b"c_header", b"c_link", b"c_bind_func", b"c_bind_value"):
            info.has_c_forms = True

        if depth == 0 and at_statement_start:
            if text == b"export":
                _scan_export(info, index)
            elif text in (b"c_header", b"c_link"):
                _scan_c_directive(info, index)
            elif text in (b"let", b"var"):
                _scan_binding(info, index)

        # 语句开始状态：深度 0 的 `;` 之后是新语句。
        at_statement_start = depth == 0 and _is(tok, b";")
        index += 1

    # 校验 export 名必须是本模块顶层绑定（08 §5.4）。
    bindings = set(info.top_bindings)
    for name, loc in info.export_names_with_loc:
        if name not in bindings:
            messages.error("export name is not a top-level binding: %s" % name,
                           loc)

    # 依赖去重但保持首次出现顺序，codegen 与 -deps 都依赖这个顺序。
    unique_deps = []
    for dep in info.deps:
        if dep not in unique_deps:
            unique_deps.append(dep)
    info.deps = unique_deps


def _scan_export(info, index):
    """消费一条 export 语句，记录名字与位置。"""
    tokens = info.tokens
    tok = tokens[index]
    if info.has_export:
        messages.error("module has more than one export statement",
                       (tok.filename, tok.line, tok.col))
    info.has_export = True
    info.export_loc = (tok.filename, tok.line, tok.col)

    names = []
    cursor = index + 1
    expect_name = True
    while cursor < len(tokens) and tokens[cursor].kind != "EOF":
        current = tokens[cursor]
        if _is(current, b";"):
            break
        if expect_name:
            if current.kind != "IDENT":
                messages.error("expected a name in export, got '%s'"
                               % current.display(),
                               (current.filename, current.line, current.col))
                break
            names.append((current.display(),
                          (current.filename, current.line, current.col)))
            expect_name = False
        else:
            if _is(current, b","):
                expect_name = True
                cursor += 1
                # 允许末尾逗号：export a, b,;
                if cursor < len(tokens) and _is(tokens[cursor], b";"):
                    break
                continue
            messages.error("expected ',' or ';' in export, got '%s'"
                           % current.display(),
                           (current.filename, current.line, current.col))
            break
        cursor += 1

    if not names:
        messages.error("export needs at least one name",
                       (tok.filename, tok.line, tok.col))
    info.exports = [name for name, _loc in names]
    info.export_names_with_loc = names
    if len(set(info.exports)) != len(info.exports):
        messages.error("duplicate name in export",
                       (tok.filename, tok.line, tok.col))


def _scan_c_directive(info, index):
    """消费 `c_header "x";` / `c_link "x";`。"""
    tokens = info.tokens
    tok = tokens[index]
    is_header = tok.text == b"c_header"
    cursor = index + 1
    if cursor >= len(tokens) or tokens[cursor].kind != "STR":
        messages.error("%s needs a string literal"
                       % tok.text.decode(), (tok.filename, tok.line, tok.col))
        return
    value = tokens[cursor].value.decode("utf-8", "replace")
    cursor += 1
    if cursor >= len(tokens) or not _is(tokens[cursor], b";"):
        messages.error("%s needs ';'"
                       % tok.text.decode(), (tok.filename, tok.line, tok.col))
        return
    target = info.headers if is_header else info.links
    if value not in target:
        target.append(value)


def _scan_binding(info, index):
    """记录顶层 let/var 的名字；若是 `let x = import("m")` 再记依赖。"""
    tokens = info.tokens
    kind_tok = tokens[index]
    cursor = index + 1
    if cursor >= len(tokens) or tokens[cursor].kind != "IDENT":
        return                        # 语法错误留给解析期
    name_tok = tokens[cursor]
    name = name_tok.display()
    if name not in info.top_bindings:
        info.top_bindings.append(name)

    # 形状：let NAME = import ( STR )
    def at(offset, text, kind=None):
        pos = cursor + offset
        if pos >= len(tokens):
            return False
        tok = tokens[pos]
        if kind is not None and tok.kind != kind:
            return False
        if text is not None and not _is(tok, text):
            return False
        return True

    if kind_tok.text == b"let" and at(1, b"=") and at(2, b"import") \
            and at(3, b"(", "PUNCT") and at(4, None, "STR") and at(5, b")"):
        module_tok = tokens[cursor + 4]
        module = module_tok.value.decode("utf-8", "replace")
        loc = (module_tok.filename, module_tok.line, module_tok.col)
        if _invalid_module_name(module):
            messages.error("invalid module name: %s" % module, loc)
            return
        info.deps.append(module)
        info.dep_locs.setdefault(module, loc)
        info.import_bindings[name] = module


# ---------------------------------------------------------------------------
# 扫描整个可达模块图
# ---------------------------------------------------------------------------
def scan(entry_path, search_paths, need_entry=True):
    """从入口文件出发做深度优先扫描，返回 (graph, order, entry)。

    graph : path -> ModuleInfo
    order : 依赖在前、入口在后的模块列表（生成初始化顺序）
    entry : 入口模块（need_entry=False 时可能为 None）
    """
    graph = {}
    order = []
    name_to_info = {}
    visiting = []                 # [(path, module_name)]，环检测用
    file_id_counter = [0]

    entry_abs = os.path.abspath(entry_path)
    entry_name = _entry_module_name(entry_abs)

    def visit(path, module_name, import_loc):
        # 08 §1：模块名不含 . / ..，解析出的路径不需要规范化；直接比字符串。
        key = os.path.normcase(os.path.abspath(path))
        if key in graph:
            return graph[key]
        for position, (stack_key, stack_name) in enumerate(visiting):
            if stack_key == key:
                chain = [name for _k, name in visiting[position:]]
                chain.append(module_name)
                messages.error("cyclic import: %s" % " -> ".join(chain),
                               import_loc)
                raise ScanError("cyclic import")

        file_id = file_id_counter[0]
        file_id_counter[0] += 1
        info = ModuleInfo(name=module_name, path=key,
                          display=module_name + ".mud", file_id=file_id)

        visiting.append((key, module_name))
        try:
            source = _read_source(path)
            info.tokens = lexer.tokenize(source, info.display, file_id)
            if messages.counts()[0]:
                raise ScanError("lex error")
            info.export_names_with_loc = []
            scan_top_level(info, source)
            if messages.counts()[0]:
                raise ScanError("scan error")

            # 递归扫描依赖（先记录，解析期才真正 parse）。
            for dep_name in info.deps:
                dep_loc = info.dep_locs.get(dep_name)
                dep_path = resolve_module(dep_name, search_paths)
                if dep_path is None:
                    messages.error("module not found: %s" % dep_name, dep_loc)
                    raise ScanError("module not found")
                dep_info = visit(dep_path, dep_name, dep_loc)
                info.dep_infos[dep_name] = dep_info
                if dep_name != dep_info.name \
                        and dep_name not in dep_info.alias_names:
                    dep_info.alias_names.append(dep_name)
        finally:
            visiting.pop()

        graph[key] = info
        name_to_info.setdefault(module_name, info)
        order.append(info)
        return info

    visit(entry_abs, entry_name, None)
    if messages.counts()[0]:
        raise ScanError("scan failed")

    entry = _determine_entry(order, need_entry)
    return graph, order, entry


def _determine_entry(order, need_entry):
    """入口 = 可达模块中唯一导出 main 的那个（01 §1、08 §2.1）。"""
    candidates = [info for info in order if "main" in info.exports]
    if not need_entry:
        return candidates[0] if len(candidates) == 1 else None
    if not candidates:
        messages.error("no entry: no module exports main")
        raise ScanError("no entry")
    if len(candidates) > 1:
        names = sorted(info.display for info in candidates)
        messages.error("ambiguous entry: %s" % ", ".join(names))
        raise ScanError("ambiguous entry")
    return candidates[0]


# ---------------------------------------------------------------------------
# 解析后的校验
# ---------------------------------------------------------------------------
def _walk(node):
    """遍历 AST（与 parser._walk 同构，这里独立一份免得跨模块依赖私有名）。"""
    if isinstance(node, list):
        for item in node:
            yield from _walk(item)
        return
    if not is_dataclass(node):
        return
    if hasattr(node, "line") and hasattr(node, "col"):
        yield node
    for field_info in dataclass_fields(node):
        value = getattr(node, field_info.name)
        if is_dataclass(value) or isinstance(value, list):
            yield from _walk(value)


def validate(graph, order, entry):
    """解析完成后的跨模块与结构校验。

    检查项（01 §8、08 §5、07 §1）：

    * main 必须是 0 参数函数；
    * 绑定模块只能有 c_bind 声明；
    * import 必须是顶层 let 的整个右侧；
    * 跨模块字段必须是对方 export 过的名字。
    """
    ok = True

    if entry is not None:
        _validate_main(entry)

    name_to_info = {}
    for info in order:
        name_to_info[info.name] = info
        # 同一文件可能被不同模块用不同名字 import；跨模块校验要认得别名。
        for dep_name, dep_info in info.dep_infos.items():
            name_to_info.setdefault(dep_name, dep_info)

    for info in order:
        _validate_imports(info)
        _validate_binding_module(info)
        if not _validate_cross_module(info, name_to_info):
            ok = False

    return ok


def _validate_main(entry):
    """入口模块的 main 必须是 0 参数函数（01 §1）。"""
    for stmt in entry.stmts:
        if isinstance(stmt, (Let, Var)) and stmt.name == "main":
            if not isinstance(stmt.value, Lambda):
                messages.error("main must be a 0-parameter function",
                               (stmt.file, stmt.line, stmt.col))
            elif len(stmt.value.params) != 0:
                messages.error("main must be a 0-parameter function",
                               (stmt.value.file, stmt.value.line,
                                stmt.value.col))
            return
    # 出现在导出表里却没解析到顶层绑定，扫描期本该拦住，走到这里说明有 bug。
    messages.panic("entry module exports main but has no main binding")


def _validate_imports(info):
    """import 只能是顶层 let 的整个右侧（08 §4）。"""
    for stmt in info.stmts:
        if isinstance(stmt, (Let, Var)):
            if isinstance(stmt.value, Import):
                if isinstance(stmt, Var):
                    messages.error("import is only allowed in a top-level "
                                   "'let'", (stmt.file, stmt.line, stmt.col))
                continue
            # 右侧不是 Import，但子树里出现了 Import —— 非法。
            for node in _walk(stmt.value):
                if isinstance(node, Import):
                    messages.error("import must be the whole initializer of "
                                   "a top-level let",
                                   (node.file, node.line, node.col))
        else:
            for node in _walk(stmt):
                if isinstance(node, Import):
                    messages.error("import is only allowed in a top-level "
                                   "let", (node.file, node.line, node.col))


def _validate_binding_module(info):
    """c_bind_* 只能作为顶层 let/var 的整个右侧（07 §1、08 §7）。

    v3.13 允许一个模块同时有绑定与 nblang 实现（08 §7 的 string/io 就是
    "薄绑定 + 组合层"），所以不再限制"绑定模块只能有 c_bind 声明"；
    但绑定本身仍然只能出现在顶层初始化的位置，不能藏进函数体。
    """
    allowed = set()
    for position, stmt in enumerate(info.stmts):
        if isinstance(stmt, (Let, Var)) and isinstance(
                stmt.value, (BindFunc, BindValue)):
            allowed.add(position)
    for position, stmt in enumerate(info.stmts):
        if position in allowed:
            continue
        for node in _walk(stmt):
            if isinstance(node, (BindFunc, BindValue)):
                messages.error("c_bind_* is only allowed as the initializer "
                               "of a top-level let",
                               (node.file, node.line, node.col))


def _validate_cross_module(info, name_to_info):
    """`mod.name` 里的 name 必须是 mod 导出过的（08 §5.5）。"""
    ok = True
    for stmt in info.stmts:
        for node in _walk(stmt):
            if not isinstance(node, Field) or not isinstance(node.recv, Sym):
                continue
            module_name = info.import_bindings.get(node.recv.name)
            if module_name is None:
                continue
            target = name_to_info.get(module_name)
            # 依赖在扫描期已保证可达；取不到说明图有 bug。
            if target is None:
                messages.panic("module %s missing from graph" % module_name)
            if node.name not in target.exports:
                messages.error("module '%s' has no export: %s"
                               % (module_name, node.name),
                               (node.file, node.line, node.col))
                ok = False
    return ok