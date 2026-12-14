#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""nblc（stage0，Python 参考实现）——**已冻结，只读**。

冻结于 `v3.36-genesis`：见 `stage0/FROZEN.md` 与 `docs/bootstrap.md`。
从这里起，语言/降级的改动只进 `stage1/`，链子是

    stage0（冻结，仅用于重建锚点） -> old nblc -> mainline stage1 -> 自举

这个文件仍然能跑、仍然是语义参考，但**不再接受新功能**：改它就破坏了锚点的
可重建性（同一个 tag 会编出不同的编译器）。

---
nblc - nblang stage0 编译器：把 .mud 源文件编译成 C 源码。

流水线（spec/04-interfaces.md §3）：

    scan(入口) -> 逐模块 read/tokenize/parse -> validate -> generate -> 写输出

`nblc` **从不调用 C 编译器**：它只产出文本；`cc` 由 build.py / 测试运行器
调用（04 §3、06-roadmap S0）。

命令行（04 §8）：

    nblc [-tokens|-ast|-ir|-S|-c] [-I DIR] [-deps] [-o PATH] file.mud

* 默认：生成 C 源码，写到 `-o`，没给就写 stdout；
* `-c`：只跑前端（scan/parse/validate），不产出任何文件；
* `-tokens`：打印 token 流（快照测试用）；
* `-ast`：打印 AST 的紧凑形式（快照测试用）；
* `-deps`：打印模块依赖图；
* `-ir`：打印 09 §9 的降级文本（快照测试用）；
* `-S`：S5 才定义，现在报用法错误（退 2）；
* `-I DIR`：追加模块搜索路径，可重复；
* `-o PATH`：C 输出路径（nblc 不产可执行文件）；
* `-v`：打印版本；`-V`：打开调试消息。

退出码（01 §12）：0 成功；1 编译错误；2 用法错误。
"""

import argparse
import os
import sys

# 让 stage0 目录里的模块能按顶层名字互相 import（类似 -m stage0.nblc 但更简单）。
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import emit_c             # noqa: E402
import lexer              # noqa: E402
import lower              # noqa: E402
import messages           # noqa: E402
import modules            # noqa: E402
import parser             # noqa: E402
from util import VERSION  # noqa: E402


def _configure_stdio():
    """产物与消息统一用 LF：09 §8 要求生成 C 只有 `\\n`，快照也按字节比对。

    Windows 的文本模式会把 `\\n` 翻译成 CRLF；写文件时我们显式用了
    `newline="\\n"`，但写 stdout 的几种模式（默认 C、-tokens/-ast/-ir）
    走的是 `sys.stdout`，这里统一关掉翻译，保证跨平台逐字节一致。
    """
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(newline="\n")
        except (AttributeError, ValueError):
            pass


def build_arg_parser():
    """定义命令行。"""
    ap = argparse.ArgumentParser(
        prog="nblc",
        description="nblang stage0 compiler: .mud -> C source. "
                    "nblc never invokes a C compiler.")
    ap.add_argument("source", metavar="file.mud", nargs="?",
                    help="entry file: the starting point for module scanning "
                         "(the entry module itself is the one exporting main)")

    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("-tokens", action="store_true",
                      help="print the token stream and exit")
    mode.add_argument("-ast", action="store_true",
                      help="print the AST in compact form and exit")
    mode.add_argument("-ir", action="store_true",
                      help="print the lowered IR (09-lowering.md §9) and exit")
    mode.add_argument("-S", dest="asm", action="store_true",
                      help="emit assembly (not implemented until S5)")
    mode.add_argument("-c", dest="check", action="store_true",
                      help="front-end only: scan/parse/validate, emit nothing")

    ap.add_argument("-I", dest="include_dirs", metavar="DIR", action="append",
                    default=[], help="add a module search directory (repeatable)")
    ap.add_argument("-deps", action="store_true",
                    help="print the module dependency graph and exit")
    ap.add_argument("-o", "--output", metavar="PATH",
                    help="write the generated C to PATH (nblc never produces "
                         "an executable; use build.py or cc for that)")
    ap.add_argument("-v", "--version", action="store_true",
                    help="print version and exit")
    ap.add_argument("-V", "--verbose", action="store_true",
                    help="enable debug messages on stderr")
    return ap


def _fail_usage(msg):
    """用法错误：写一条 message，退出码 2（01 §12）。"""
    messages.error(msg)
    messages.summary()
    return 2


def _read_file(path):
    """读入口文件；失败返回 None 并记账。"""
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as exc:
        messages.error("cannot read '%s': %s"
                       % (modules.entry_module_name(path),
                          exc.strerror or exc))
        return None


def _dump_tokens(source_path):
    """-tokens：每行 `<kind> <text> @<line>:<col>`（04 §5）。"""
    data = _read_file(source_path)
    if data is None:
        return 1
    tokens = lexer.tokenize(data, modules.entry_module_name(source_path), 0)
    if messages.counts()[0]:
        messages.summary()
        return 1
    out = sys.stdout
    messages.debug("tokens: %d (including EOF)" % len(tokens))
    for tok in tokens:
        # 04 §5.2：词素原文；字符串按 §5.1 转义（其余 kind 原样）。
        text = parser.escape_bytes(tok.value) if tok.kind == "STR" \
            else tok.display()
        out.write("%s %s @%d:%d\n" % (tok.kind, text, tok.line, tok.col))
    out.flush()
    return 0


def _dump_ast(source_path):
    """-ast：与源码同形的紧凑形式，一条语句一行（04 §5）。"""
    data = _read_file(source_path)
    if data is None:
        return 1
    display = modules.entry_module_name(source_path)
    tokens = lexer.tokenize(data, display, 0)
    if messages.counts()[0]:
        messages.summary()
        return 1
    try:
        stmts = parser.parse(tokens, display,
                             os.path.splitext(os.path.basename(source_path))[0])
    except parser.ParseError:
        messages.summary()
        return 1
    messages.debug("ast: %d top-level statements" % len(stmts))
    sys.stdout.write(parser.format_ast(stmts))
    sys.stdout.flush()
    return 0


def _dump_deps(source_path, search_paths):
    """-deps：打印模块依赖图（04 §8、08 §6）。格式：`<模块名>: <依赖>...`。"""
    try:
        _graph, order, _entry = modules.scan(source_path, search_paths,
                                             need_entry=False)
    except (modules.ScanError, parser.ParseError):
        messages.summary()
        return 1
    if messages.counts()[0]:
        messages.summary()
        return 1
    messages.debug("deps: %d module(s)" % len(order))
    for info in order:
        deps = ", ".join(info.deps) if info.deps else "-"
        sys.stdout.write("%s: %s\n" % (info.display, deps))
    sys.stdout.flush()
    return 0


def _write_c(text, output_path, links):
    """把生成的 C 与 `<输出>.libs` 写到磁盘（nblc 只产文本）。"""
    if output_path is None:
        sys.stdout.write(text)
        sys.stdout.flush()
        messages.debug("wrote C to stdout (%d chars)" % len(text))
        # 没有输出路径就没有"输出旁的 .libs"；只提示真正的外部库，
        # nbrt 是运行时本身，构建脚本总会单独链接它，不必刷存在感。
        external = [link for link in links if link != "nbrt"]
        if external:
            messages.note("c_link libraries are not written when output is "
                          "stdout: %s"
                          % ", ".join("-l" + link for link in external))
        return 0

    # nblc 从不调用 cc（04 §3）。把 -o 写成 .exe 是最常见的一处误会，
    # 提前警告一句，比等 `.\a.exe` 报"不是有效程序"友好。
    if not output_path.lower().endswith(".c"):
        messages.warning("nblc only emits C source: '%s' will be a C file, "
                         "not an executable; use build.py or cc"
                         % modules.display_path(output_path))

    try:
        with open(output_path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    except OSError as exc:
        messages.error("cannot write '%s': %s"
                       % (modules.display_path(output_path),
                          exc.strerror or exc))
        return 1

    # c_link 记进输出旁的 <输出>.libs，由外层脚本交给链接器（07 §1）。
    libs_path = output_path + ".libs"
    try:
        if links:
            with open(libs_path, "w", encoding="utf-8", newline="\n") as f:
                for link in links:
                    f.write("-l%s\n" % link)
        elif os.path.isfile(libs_path):
            os.remove(libs_path)      # 没有链接需求时清掉上次的残留
    except OSError as exc:
        messages.error("cannot write '%s': %s"
                       % (modules.display_path(libs_path),
                          exc.strerror or exc))
        return 1
    return 0


def _debug_modules(order, stage):
    """-V 时把模块摘要打到 stderr（不影响产物，也不参与快照比对）。"""
    if not messages.debugging():
        return
    for info in order:
        exports = ", ".join(info.exports) if info.exports else "-"
        deps = ", ".join(info.deps) if info.deps else "-"
        messages.debug("%s: module %s (file_id=%d, tokens=%d, "
                       "top-level=%d, exports=%s, deps=%s)"
                       % (stage, info.display, info.file_id,
                          len(info.tokens), len(info.top_bindings),
                          exports, deps))


def _debug_lowered(lowered):
    """-V 时打印每个模块降级后的函数数/临时变量上限/glue 行数。"""
    if not messages.debugging():
        return
    for module in lowered:
        max_temps = module["init"]["temps"]
        for fn in module["fns"]:
            if fn["temps"] > max_temps:
                max_temps = fn["temps"]
        messages.debug("lower: %s -> %d closures, max %d temps, "
                       "%d glue lines"
                       % (module["name"], len(module["fns"]), max_temps,
                          len(module["glue"])))


def _frontend(source_path, search_paths):
    """scan → 逐模块 parse → validate。返回 (order, entry)；失败返回 None。"""
    messages.debug("source: %s" % modules.entry_module_name(source_path))
    messages.debug("search path: %s" % os.pathsep.join(search_paths))
    try:
        graph, order, entry = modules.scan(source_path, search_paths)
        if messages.counts()[0]:
            raise modules.ScanError("scan failed")
        messages.debug("scan: %d reachable module(s), entry=%s"
                       % (len(order), entry.display))
        _debug_modules(order, "scan")
        for info in order:
            info.stmts = parser.parse(info.tokens, info.display, info.name)
        if messages.counts()[0]:
            raise parser.ParseError("parse failed")
        for info in order:
            messages.debug("parse: %s -> %d top-level statements"
                           % (info.display, len(info.stmts)))
        modules.validate(graph, order, entry)
        if messages.counts()[0]:
            raise modules.ScanError("validate failed")
        messages.debug("validate: ok")
        return order, entry
    except (modules.ScanError, parser.ParseError):
        return None


def compile_file(source_path, search_paths, output_path, mode="c"):
    """完整编译流程：scan → parse → validate → lower → emit → 写输出。"""
    frontend = _frontend(source_path, search_paths)
    if frontend is None:
        messages.summary()
        return 1
    order, entry = frontend

    if mode == "check":
        messages.debug("front-end check: ok")
        messages.summary()
        return 0

    try:
        messages.debug("lower: %d module(s)" % len(order))
        lowered = lower.lower(order)
        _debug_lowered(lowered)
    except lower.LowerError:
        messages.summary()
        return 1

    if mode == "ir":
        text = emit_c.generate_ir(order, lowered)
        messages.debug("ir: %d chars" % len(text))
        sys.stdout.write(text)
        sys.stdout.flush()
        messages.summary()
        return 0

    try:
        text, links = emit_c.generate_c(order, lowered)
    except AssertionError as exc:
        messages.panic(str(exc))
        return 2
    messages.debug("emit: %d chars of C, link flags=%s"
                   % (len(text), " ".join("-l" + link for link in links)))

    status = _write_c(text, output_path, links)
    messages.summary()
    return status


# 递归下降的栈深度：一层括号大约吃掉十来个 Python 栈帧（每个优先级一层）。
# 默认 1000 层只够 ~90 层括号，正常程序都不止；调到 20000 后由下面的
# RecursionError 兜底给出干净诊断，而不是把 traceback 抖给用户。
sys.setrecursionlimit(max(sys.getrecursionlimit(), 20000))


def _compile(source_path, search_paths, output, mode):
    """跑完整流水线；把"嵌套太深"变成一条诊断（01 §12），不输出 traceback。"""
    try:
        return compile_file(source_path, search_paths, output, mode)
    except RecursionError:
        messages.error("nesting too deep (recursive descent gave up)")
        messages.summary()
        return 1


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    _configure_stdio()
    opts = build_arg_parser().parse_args(argv)

    messages.set_prog("nblc")
    messages.set_debug(opts.verbose)
    messages.debug("nblc %s" % VERSION)

    if opts.version:
        sys.stdout.write("nblc %s\n" % VERSION)
        return 0

    if opts.asm:
        return _fail_usage("-S is not implemented yet")

    if opts.source is None:
        return _fail_usage("missing source file")

    source_path = opts.source
    if not os.path.isfile(source_path):
        return _fail_usage("no such file: %s" % source_path)
    if not source_path.endswith(".mud"):
        return _fail_usage("%s: unknown file suffix (expected .mud)"
                           % source_path)

    if opts.tokens:
        return _dump_tokens(source_path)
    if opts.ast:
        return _dump_ast(source_path)

    search_paths = modules.build_search_path(source_path, opts.include_dirs)
    if opts.deps:
        return _dump_deps(source_path, search_paths)

    mode = "ir" if opts.ir else ("check" if opts.check else "c")
    return _compile(source_path, search_paths, opts.output, mode)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
