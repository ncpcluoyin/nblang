# -*- coding: utf-8 -*-
"""emit_c - 降级结果 → 定长格式的 C 文本（spec/09-lowering.md §8）。

这里**不做任何决定**：临时变量、标签、作用域切换都已在 lower.py 里定死；
本模块只按 09 §8 的格式把语句、声明、模块记录、启动序列拼起来。

产物格式硬要求（09 §8、§10）：

* 4 空格缩进、`\\n` 换行、不折行、函数体内不空行；
* 顶层声明之间一个空行；
* 不写注释、不写版本号/时间戳/绝对路径；
* `#include` → runtime 原型 → 模块全局 → `fn_*`/`init_*` → `main`；
* 同一份源码两次编译必须逐字节相同。
"""

import runtime_h


def _section(lines):
    """把若干行组成一个顶层声明块（末尾不带空行）。"""
    return "\n".join(lines)


def _emit_function(fn, name):
    """一个降级后的 C 函数：声明局部变量 + 平铺语句。"""
    lines = []
    if fn["name"].startswith("fn_"):
        lines.append("static NbVal %s(NScope *env, NbVal *argv, int64_t argc) {"
                     % fn["name"])
    else:
        lines.append("static NbVal %s(void) {" % fn["name"])
    if fn["temps"]:
        lines.append("    NbVal %s;" % ", ".join("t%d" % i
                                                for i in range(fn["temps"])))
    for argv_name, size in fn["argv"]:
        lines.append("    NbVal %s[%d];" % (argv_name, size))
    # 09 §2（v3.36）：槽位名/冻结位是 static const 表，栈作用域与字面量在
    # 函数内一次性声明；都不带运行期开销。
    for line in fn["statics"]:
        lines.append("    " + line)
    for line in fn["decls"]:
        lines.append("    " + line)
    for statement in fn["lines"]:
        lines.append("    " + statement)
    lines.append("}")
    return _section(lines)


def _sorted_fns(module):
    """09 §3：fn 编号按降级顺序分配，定义也按编号输出。"""
    return sorted(module["fns"], key=lambda fn: fn["id"])


def _emit_ir(module, file_name):
    """-ir 文本：每个函数一段，首行 `fn_k @<模块名>:<行>`，每条语句缩进 2 空格。"""
    out = []
    for fn in _sorted_fns(module):
        out.append("%s @%s:%d" % (fn["name"], file_name, fn["line"]))
        for line in fn["ir"]:
            out.append("  " + line)
        out.append("")
    init = module["init"]
    out.append("%s @%s:1" % (init["name"], file_name))
    for line in init["ir"]:
        out.append("  " + line)
    return "\n".join(out)


def _file_names(order):
    """file_id → 显示名：模块名（04 §1；不用物理路径，保证无绝对路径）。"""
    by_id = {}
    for info in order:
        by_id[info.file_id] = info.name
    return [by_id[i] for i in range(len(by_id))]


def _links(order):
    """链接库：runtime（nbrt）在前，然后按模块顺序收集 c_link。"""
    result = ["nbrt"]
    for info in order:
        for link in info.links:
            if link not in result:
                result.append(link)
    return result


def generate_c(order, lowered):
    """返回 (C 源文本, 链接库列表)。"""
    c_headers = []
    for info in order:
        for header in info.headers:
            if header not in c_headers:
                c_headers.append(header)

    parts = []

    # 1. #include（标准头 + c_header）；标准头来自 runtime/nbrt.h 的开头。
    include_lines = runtime_h.includes().rstrip("\n").split("\n")
    include_lines.extend("#include <%s>" % header for header in c_headers)
    parts.append(_section(include_lines))

    # 2. runtime 原型（09 §8：先 #include，再 runtime 原型）；原样来自 nbrt.h。
    parts.append(runtime_h.decls().rstrip("\n"))

    # 3. 文件表（panic 用 file_id 查名字；定义在生成的 C 里，runtime 只 extern）
    names = _file_names(order)
    table = ["const char *const nb_file_names[] = {%s};"
             % ", ".join(_c_string(name.encode("utf-8")) for name in names),
             "const int64_t nb_file_count = %d;" % len(names)]
    parts.append(_section(table))

    # 4. 模块记录全局（09 §8：runtime 原型之后是 nb_mod_*）
    globals_lines = ["static NbVal nb_mod_%s;" % module["mangled"]
                     for module in lowered]
    parts.append(_section(globals_lines))

    # 5. FFI glue（每个模块的绑定，按模块顺序、源码顺序）
    glue_lines = []
    for module in lowered:
        glue_lines.extend(module["glue"])
    if glue_lines:
        parts.append(_section(glue_lines).rstrip("\n"))

    # 6. 闭包函数前置声明（函数之间可能互相引用）
    forward = []
    for module in lowered:
        for fn in _sorted_fns(module):
            forward.append("static NbVal %s(NScope *env, NbVal *argv, "
                           "int64_t argc);" % fn["name"])
    if forward:
        parts.append(_section(forward))

    # 7. 函数定义：按模块初始化顺序，模块内 fn 编号递增，再放 init
    for module in lowered:
        for fn in _sorted_fns(module):
            parts.append(_emit_function(fn, fn["name"]))
        parts.append(_emit_function(module["init"], module["init"]["name"]))

    # 8. 启动序列
    main_lines = ["int main(int argc, char **argv) {",
                  "    nb_startup(argc, argv);"]
    for module in lowered:
        main_lines.append("    %s();" % module["init"]["name"])
    entry = _entry_module(order, lowered)
    main_lines.append('    nb_call(nb_field(nb_mod_%s, "main", 4), NULL, 0);'
                      % entry)
    main_lines.append("    return 0;")
    main_lines.append("}")
    parts.append(_section(main_lines))

    text = "\n\n".join(part for part in parts if part) + "\n"
    return text, _links(order)


def _entry_module(order, lowered):
    """入口模块的 mangled 名：可达模块中唯一导出 main 的那个。

    mangled 名由 lower 按 09 §3 的单射规则算好（`lowered[i]["mangled"]`），
    这里**不要**再写一份替换规则——两份规则一旦漂移，启动序列就会调一个
    不存在的 `nb_mod_*`。
    """
    by_name = {module["name"]: module for module in lowered}
    for info in order:
        if "main" in info.exports:
            module = by_name.get(info.name)
            if module is None:
                break
            return module["mangled"]
    raise AssertionError("no entry module")


def generate_ir(order, lowered):
    """-ir 的完整文本（09 §9）。"""
    out = []
    for module in lowered:
        out.append(_emit_ir(module, module["name"]))
    return "\n\n".join(out) + "\n"


def _c_string(data):
    out = ['"']
    for b in data:
        if b == 0x22:
            out.append('\\"')
        elif b == 0x5C:
            out.append("\\\\")
        elif 0x20 <= b <= 0x7E:
            out.append(chr(b))
        else:
            out.append("\\%03o" % b)
    out.append('"')
    return "".join(out)
