# -*- coding: utf-8 -*-
"""compare.py - 参考编译器与 stage1（nblang 版 nblc）的差分对比。

参考端默认是 stage0（Python 版）。stage0 冻结（v3.36-genesis）之后，语言/
降级的改动只进 stage1，那时用 `--ref build/old/nblc` 指到上一版编译器：
链子变成 old -> mainline，逐字节对拍仍然成立（改动前的形状由 `--ref` 锁住，
改动后的形状由 tests/golden 锁住）。

S1 的目标是**逐字节相同**（spec/06-roadmap.md §2），所以调试期间最省事的
办法不是"看输出像不像"，而是同一份源码喂给两个编译器、逐字节比 stdout。
这个脚本就是那把尺子：

    1. 用 stage0 把 stage1/nblc.mud 编成 build/stage1-nblc(.exe)；
    2. 对语料里每个 .mud、每个前端 flag，各跑两个编译器；
    3. 比退出码、stdout、stderr，把第一处差异（字节号 + 上下文）打出来。

用法：

    python stage1/tests/compare.py                 # 全部 flag、全部语料
    python stage1/tests/compare.py -k std/core     # 只看路径含 std/core 的文件
    python stage1/tests/compare.py -f -tokens      # 只比一个 flag
    python stage1/tests/compare.py --no-build      # 复用已有的 stage1 可执行文件
    python stage1/tests/compare.py -v              # 失败时打印完整输出

分类：

    OK      两个编译器完全一致；
    TODO    stage1 报 "… is not implemented yet"（退 2），即该阶段还没落地；
    FAIL    其它任何不一致（退出码 / stdout / stderr）。

退出码：0 = 没有 FAIL；1 = 有 FAIL；2 = 构建 stage1 失败。
"""

import argparse
import glob
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
STAGE0 = os.path.join(ROOT, "stage0")
NBLC0 = os.path.join(STAGE0, "nblc.py")
# 参考编译器的命令行前缀（.py 走当前解释器，其余当可执行文件）与显示名。
REF_CMD = [sys.executable, NBLC0]
REF_LABEL = "stage0"
BUILD = os.path.join(ROOT, "build")
STAGE1_EXE = os.path.join(BUILD, "stage1-nblc")
if os.name == "nt":
    STAGE1_EXE += ".exe"

# 语料：仓库里所有"能当输入"的 .mud。反例（tests/compile_errors）也在内——
# 它们最能暴露诊断文本与时机的差异，不能只拿好例子测。
CORPUS_DIRS = (
    "tests/cases",
    "tests/cli",
    "tests/compile_errors",
    "tests/ir",
    "tests/golden",
    "examples",
    "std",
    "stage1",
)
CORPUS_FILES = ("guess.mud", "toy.mud")

# 前端 flag（04 §8）。空串 = 默认编译（产出 C 写 stdout）。
FLAGS = ("-tokens", "-ast", "-deps", "-ir", "-c", "")


def flag_label(flag):
    return flag if flag else "(default C)"


def collect_corpus():
    """返回语料文件列表（绝对路径，去重排序）。"""
    files = []
    for rel in CORPUS_DIRS:
        pattern = os.path.join(ROOT, rel, "**", "*.mud")
        files.extend(glob.glob(pattern, recursive=True))
    for rel in CORPUS_FILES:
        path = os.path.join(ROOT, rel)
        if os.path.isfile(path):
            files.append(path)
    return sorted(set(files))


def build_stage1(verbose, builder=None):
    """用 builder（默认参考编译器）编译 stage1；返回 True/False。"""
    cmd = [sys.executable, os.path.join(ROOT, "build.py"),
           os.path.join(ROOT, "stage1", "nblc.mud"), "-o", STAGE1_EXE]
    if builder is not None:
        cmd += ["--nblc", builder]
    proc = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE)
    if proc.returncode != 0:
        sys.stderr.write("compare: building stage1 failed (%d)\n"
                         % proc.returncode)
        sys.stderr.write(proc.stdout.decode("utf-8", "replace"))
        sys.stderr.write(proc.stderr.decode("utf-8", "replace"))
        return False
    if verbose:
        sys.stderr.write(proc.stderr.decode("utf-8", "replace"))
    return True


def run_compiler(argv, cwd):
    """跑一次编译器，返回 (rc, stdout, stderr)，全部按字节。"""
    try:
        proc = subprocess.run(argv, cwd=cwd, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=60)
    except subprocess.TimeoutExpired:
        return -1, b"", b"<timeout>"
    return proc.returncode, proc.stdout, proc.stderr


def first_difference(expected, actual):
    """返回人类可读的"第一处不同"，完全相同时给 None。"""
    if expected == actual:
        return None
    limit = min(len(expected), len(actual))
    for i in range(limit):
        if expected[i] != actual[i]:
            start = max(0, i - 30)
            return ("byte %d: %s=%r stage1=%r"
                    % (i, REF_LABEL, expected[start:i + 30], actual[start:i + 30]))
    if len(expected) < len(actual):
        return "stage1 has extra bytes: %r" % (actual[len(expected):][:80],)
    return "stage1 is missing bytes: %r" % (expected[len(actual):][:80],)


def classify(source, flag, out0, out1):
    """比一次，返回 (状态, 说明)。"""
    rc0, stdout0, stderr0 = out0
    rc1, stdout1, stderr1 = out1

    if rc1 == 2 and b"is not implemented yet" in stderr1:
        return "TODO", "-"

    problems = []
    if rc0 != rc1:
        problems.append("exit %d vs %d" % (rc0, rc1))
    diff = first_difference(stdout0, stdout1)
    if diff is not None:
        problems.append("stdout " + diff)
    diff = first_difference(stderr0, stderr1)
    if diff is not None:
        problems.append("stderr " + diff)
    if problems:
        return "FAIL", "; ".join(problems)
    return "OK", "-"


def main(argv=None):
    ap = argparse.ArgumentParser(prog="stage1/tests/compare.py",
                                 description="stage0/stage1 逐字节差分对比")
    ap.add_argument("-k", "--filter", metavar="SUBSTR",
                    help="只跑路径里含 SUBSTR 的语料")
    ap.add_argument("-f", "--flag", metavar="FLAG",
                    help="只比一个 flag（如 -tokens；给空串 '' 表示默认编译）")
    ap.add_argument("--no-build", action="store_true",
                    help="不重新构建 stage1，直接用 build/stage1-nblc")
    ap.add_argument("--bin", metavar="PATH",
                    help="指定 stage1 可执行文件（默认 build/stage1-nblc）；"
                         "并行开发时各人用自己的产物，避免互相覆盖")
    ap.add_argument("-v", "--verbose", action="store_true",
                    help="失败时打印两个编译器的完整输出")
    ap.add_argument("--ref", metavar="PATH",
                    help="参考编译器（默认 stage0/nblc.py）。stage0 冻结后用 "
                         "上一版 stage1 产物，例如 build/old/nblc")
    ap.add_argument("--build-with", metavar="PATH",
                    help="用哪个编译器构建被测的 stage1（默认同 --ref）")
    opts = ap.parse_args(argv)

    global STAGE1_EXE, REF_CMD, REF_LABEL
    if opts.ref:
        ref = os.path.abspath(opts.ref)
        if not os.path.isfile(ref) and os.name == "nt" \
                and os.path.isfile(ref + ".exe"):
            ref += ".exe"
        if not os.path.isfile(ref):
            sys.stderr.write("compare: no such reference compiler: %s\n" % ref)
            return 2
        REF_CMD = [sys.executable, ref] if ref.endswith(".py") else [ref]
        REF_LABEL = "ref"
    if opts.bin:
        STAGE1_EXE = os.path.abspath(opts.bin)
    builder = os.path.abspath(opts.build_with) if opts.build_with else None
    if not opts.no_build and not build_stage1(opts.verbose, builder):
        return 2
    if not os.path.isfile(STAGE1_EXE):
        sys.stderr.write("compare: stage1 executable missing: %s\n"
                         % STAGE1_EXE)
        return 2

    flags = (opts.flag,) if opts.flag is not None else FLAGS
    corpus = collect_corpus()
    if opts.filter:
        corpus = [path for path in corpus if opts.filter in path.replace("\\", "/")]
    if not corpus:
        sys.stderr.write("compare: no corpus files matched\n")
        return 1

    # 每个 flag 一组统计；失败明细单独收集，最后统一打印。
    stats = {flag: {"OK": 0, "TODO": 0, "FAIL": 0} for flag in flags}
    failures = []
    total = len(corpus) * len(flags)
    done = 0

    for source in corpus:
        cwd = os.path.dirname(source)
        base = os.path.basename(source)
        for flag in flags:
            extra = [flag] if flag else []
            common = ["-I", ROOT] + extra
            out0 = run_compiler(REF_CMD + [base] + common, cwd)
            out1 = run_compiler([STAGE1_EXE, base] + common, cwd)
            status, reason = classify(source, flag, out0, out1)
            stats[flag][status] += 1
            if status == "FAIL":
                rel = os.path.relpath(source, ROOT).replace("\\", "/")
                failures.append((rel, flag_label(flag), reason))
                if opts.verbose:
                    failures.append(("  " + REF_LABEL + ":", "", "%r" % (out0,)))
                    failures.append(("  stage1:", "", "%r" % (out1,)))
            done += 1
            if done % 50 == 0:
                sys.stderr.write("compare: %d/%d checks\n" % (done, total))

    # ── 汇总 ──────────────────────────────────────────────────────────────
    print()
    print("%-12s %6s %6s %6s" % ("flag", "OK", "TODO", "FAIL"))
    for flag in flags:
        s = stats[flag]
        print("%-12s %6d %6d %6d"
              % (flag_label(flag), s["OK"], s["TODO"], s["FAIL"]))

    if failures:
        print()
        print("failures (%d):" % len(failures))
        for rel, label, reason in failures[:200]:
            print("  %s [%s] %s" % (rel, label, reason))
        if len(failures) > 200:
            print("  … %d more" % (len(failures) - 200))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
