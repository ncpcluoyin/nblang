# -*- coding: utf-8 -*-
"""fixpoint.py - S1 的验收脚本（spec/06-roadmap.md §2）。

判据只有一条：

    A = stage0( stage1 源码 )      # Python 版编译 nblang 版源码 -> C
    B = A( stage1 源码 )           # nblang 版编译自己        -> C
    assert A 的产物 == B 的产物     # 两份 C 文本逐字节相同

本脚本把它展开成可执行步骤：

    1. c0 = stage0(stage1/nblc.mud)          # 参考：stage0 的 C
    2. 用 c0 + nbrt.o 编出 A 可执行文件
    3. c1 = A(stage1/nblc.mud)               # nblang 版编译自己
    4. 比 c0 与 c1（fixpoint 本身）
    5. 用 c1 编出 B，再 c2 = B(stage1/nblc.mud)，比 c1 与 c2（自举后稳定）
    6. 三方差分（06 §2）：对语料里的 .mud，stage0 / A / B 三条路径的
       -tokens / -ast / -deps / -ir / C 输出必须一致

用法：

    python stage1/tests/fixpoint.py                 # 全部步骤 + 全部语料
    python stage1/tests/fixpoint.py -k std/core     # 只跑路径含 substr 的语料
    python stage1/tests/fixpoint.py --skip-three-way  # 只验 fixpoint 本身

退出码：0 通过；1 有差异；2 构建失败。
"""

import argparse
import glob
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
STAGE0 = os.path.join(ROOT, "stage0")
NBLC0 = os.path.join(STAGE0, "nblc.py")
BUILD = os.path.join(ROOT, "build", "fixpoint")
RUNTIME_DIR = os.path.join(ROOT, "runtime")
NBRT_SRCS = sorted(glob.glob(os.path.join(RUNTIME_DIR, "nbrt_*.c")))
NBRT_LIB = os.path.join(BUILD, "libnbrt.a")
AR = os.environ.get("AR", "ar")
STAGE1_ENTRY = os.path.join(ROOT, "stage1", "nblc.mud")

CC = os.environ.get("CC", "gcc")
CFLAGS = ["-std=c11", "-O2", "-Wall", "-Wextra"]

# 三方差分的语料（与 compare.py 同一批；反例也在这里，越界行为也要一致）。
CORPUS_DIRS = ("tests/cases", "tests/cli", "tests/compile_errors", "tests/ir",
               "examples", "std", "stage1")
FLAGS = ("-tokens", "-ast", "-deps", "-ir", "")


def run(argv, cwd=ROOT):
    proc = subprocess.run(argv, cwd=cwd, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE)
    return proc.returncode, proc.stdout, proc.stderr


def fail(step, detail):
    print("FAIL %s: %s" % (step, detail))
    return False


def build_runtime():
    """把 runtime/nbrt_*.c 编成 build/libnbrt.a（02 §3 v3.33 的物理划分）。"""
    os.makedirs(BUILD, exist_ok=True)
    objs = []
    for src in NBRT_SRCS:
        obj = os.path.join(BUILD,
                           os.path.splitext(os.path.basename(src))[0] + ".o")
        rc, _out, err = run([CC] + CFLAGS + ["-c", src, "-o", obj])
        if rc != 0:
            print("fixpoint: building runtime failed (%s): %s"
                  % (os.path.basename(src),
                     err.decode("utf-8", "replace")[:400]))
            return False
        objs.append(obj)
    if os.path.isfile(NBRT_LIB):
        os.remove(NBRT_LIB)
    rc, _out, err = run([AR, "rcs", NBRT_LIB] + objs)
    if rc != 0:
        print("fixpoint: ar failed: %s"
              % err.decode("utf-8", "replace")[:400])
        return False
    return True


def link(c_path, exe_path):
    """把生成的 C 与 runtime 链接成可执行文件；.libs 里只留真外部库。"""
    flags = []
    libs_path = c_path + ".libs"
    if os.path.isfile(libs_path):
        with open(libs_path, "r", encoding="utf-8") as f:
            flags = [line.strip() for line in f if line.strip()]
    flags = [f for f in flags if f != "-lnbrt"]
    if os.name == "nt":
        flags = [f for f in flags if f != "-lm"]
    rc, _out, err = run([CC] + CFLAGS + [c_path, NBRT_LIB] + flags
                        + ["-o", exe_path])
    if rc != 0:
        print("fixpoint: linking %s failed: %s"
              % (os.path.basename(exe_path),
                 err.decode("utf-8", "replace")[:400]))
        return False
    return True


def compile_with_stage0(out_c):
    """stage0 编译 stage1 自己；返回 C 文本（失败给 None）。"""
    rc, _out, err = run([sys.executable, NBLC0, STAGE1_ENTRY,
                         "-I", ROOT, "-o", out_c])
    if rc != 0:
        print("fixpoint: stage0 failed on stage1 sources: %s"
              % err.decode("utf-8", "replace")[:600])
        return None
    with open(out_c, "rb") as f:
        return f.read()


def compile_with(exe, out_c, release=False):
    """用给定编译器编译 stage1 自己；返回 C 文本（失败给 None）。"""
    extra = ["--release"] if release else []
    rc, _out, err = run([exe, STAGE1_ENTRY, "-I", ROOT] + extra + ["-o", out_c])
    if rc != 0:
        print("fixpoint: %s failed on stage1 sources: %s"
              % (os.path.basename(exe), err.decode("utf-8", "replace")[:600]))
        return None
    with open(out_c, "rb") as f:
        return f.read()


def diff_bytes(first, second):
    """返回第一处差异的人类可读描述；相同给 None。"""
    if first == second:
        return None
    limit = min(len(first), len(second))
    for i in range(limit):
        if first[i] != second[i]:
            start = max(0, i - 40)
            return ("byte %d: A=%r B=%r"
                    % (i, first[start:i + 40], second[start:i + 40]))
    if len(first) < len(second):
        return "B has extra bytes: %r" % (second[len(first):][:80],)
    return "B is missing bytes: %r" % (first[len(second):][:80],)


def collect_corpus(pattern):
    files = []
    for rel in CORPUS_DIRS:
        files.extend(glob.glob(os.path.join(ROOT, rel, "**", "*.mud"),
                               recursive=True))
    for rel in ("guess.mud", "toy.mud"):
        path = os.path.join(ROOT, rel)
        if os.path.isfile(path):
            files.append(path)
    files = sorted(set(files))
    if pattern:
        files = [f for f in files if pattern in f.replace("\\", "/")]
    return files


def run_one(compiler, source, extra):
    """跑一次编译器；stage0 是 python 脚本，其余是可执行文件。"""
    base = os.path.basename(source)
    common = [base, "-I", ROOT] + extra
    argv = ([sys.executable, NBLC0] + common if compiler == "stage0"
            else [compiler] + common)
    return run(argv, cwd=os.path.dirname(source))


def three_way(pattern, release=False):
    """三方差分：同一份源码，参考 / A / B 三条路径输出逐字节相同。

    debug 模式下参考是 stage0；release 模式下 stage0 没有这个开关，参考换成
    "A --release"，B 换成 "A_rel --release"（09 §6.1：不同模式不可比，
    release 链单独验）。
    """
    print()
    if release:
        print("== release 三方差分（A --release / A_rel --release）==")
    else:
        print("== 三方差分（参考 stage0 / A nblang 版 / B 自举后的 nblang 版）==")
    corpus = collect_corpus(pattern)
    if not corpus:
        print("fixpoint: no corpus files matched")
        return False
    if release:
        base_extra = ["--release"]
        compilers = [("A", os.path.join(BUILD, "stage1_a.exe" if os.name == "nt"
                                        else "stage1_a")),
                     ("A_rel", os.path.join(BUILD, "stage1_a_rel.exe"
                                            if os.name == "nt"
                                            else "stage1_a_rel"))]
    else:
        base_extra = []
        compilers = [("stage0", "stage0"),
                     ("A", os.path.join(BUILD, "stage1_a.exe" if os.name == "nt"
                                        else "stage1_a")),
                     ("B", os.path.join(BUILD, "stage1_b.exe" if os.name == "nt"
                                        else "stage1_b"))]
    mismatches = 0
    checks = 0
    for source in corpus:
        for flag in FLAGS:
            extra = base_extra + ([flag] if flag else [])
            results = []
            for label, exe in compilers:
                results.append((label, run_one(exe, source, extra)))
            base = results[0][1]
            for label, got in results[1:]:
                checks += 1
                if got != base:
                    mismatches += 1
                    print("MISMATCH %s [%s] %s: %s"
                          % (os.path.relpath(source, ROOT).replace("\\", "/"),
                             flag or "(default C)", label,
                             describe_mismatch(base, got)))
                    if mismatches >= 20:
                        print("fixpoint: too many mismatches, stopping")
                        return False
    if mismatches:
        return False
    print("三方差分：%d 次比较全部一致" % checks)
    return True


def describe_mismatch(expected, actual):
    rc0, out0, err0 = expected
    rc1, out1, err1 = actual
    if rc0 != rc1:
        return "exit %d vs %d" % (rc0, rc1)
    diff = diff_bytes(out0, out1)
    if diff:
        return "stdout " + diff
    diff = diff_bytes(err0, err1)
    if diff:
        return "stderr " + diff
    return "?"


def main(argv=None):
    ap = argparse.ArgumentParser(prog="stage1/tests/fixpoint.py",
                                 description="S1 fixpoint 验收")
    ap.add_argument("-k", "--filter", metavar="SUBSTR",
                    help="三方差分只跑路径含 SUBSTR 的语料")
    ap.add_argument("--skip-three-way", action="store_true",
                    help="只验 fixpoint 本身，不做三方差分")
    ap.add_argument("--release", action="store_true",
                    help="验 release 链（09 §6.1）：A --release 自举，"
                         "参考链是 stage1 自己，不是 stage0")
    opts = ap.parse_args(argv)

    if not build_runtime():
        return 2

    ok = True

    # ── 参考：stage0 编译 stage1（两种模式都要这份 C 来造 A）──────────
    c0_path = os.path.join(BUILD, "stage1_by_stage0.c")
    c0 = compile_with_stage0(c0_path)
    if c0 is None:
        return 2
    print("c0 = stage0(stage1) : %d bytes" % len(c0))
    exe_a = os.path.join(BUILD, "stage1_a.exe" if os.name == "nt" else "stage1_a")
    if not link(c0_path, exe_a):
        return 2

    if opts.release:
        # release 链（09 §6.1）：stage0 没有 --release，参考链只能是 stage1
        # 自己——用 A（stage0 编出来的 nblang 版）--release 生成 c1，再用
        # c1 编出 A_rel，A_rel --release 应复现 c1。默认模式产物另做一次
        # "构建模式不影响生成结果"的检查（A_rel 默认 == stage0 默认）。
        c1_path = os.path.join(BUILD, "stage1_by_a_rel.c")
        c1 = compile_with(exe_a, c1_path, release=True)
        if c1 is None:
            return 2
        print("c1 = A --release    : %d bytes" % len(c1))
        exe_ar = os.path.join(BUILD,
                              "stage1_a_rel.exe" if os.name == "nt" else "stage1_a_rel")
        if not link(c1_path, exe_ar):
            return 2
        c2_path = os.path.join(BUILD, "stage1_by_a_rel2.c")
        c2 = compile_with(exe_ar, c2_path, release=True)
        if c2 is None:
            return 1
        print("c2 = A_rel --release: %d bytes" % len(c2))
        diff = diff_bytes(c1, c2)
        if diff:
            ok = fail("release-fixpoint", diff)
        else:
            print("PASS release-fixpoint：c1 与 c2 逐字节相同")
        c3_path = os.path.join(BUILD, "stage1_default_by_a_rel.c")
        c3 = compile_with(exe_ar, c3_path, release=False)
        if c3 is None:
            return 1
        diff = diff_bytes(c0, c3)
        if diff:
            ok = fail("mode-independence", diff)
        else:
            print("PASS mode-independence：release 版编译器默认模式产物 == stage0 产物")
        if not opts.skip_three_way:
            if not three_way(opts.filter, release=True):
                ok = False
    else:
        # ── debug 链：stage0 → A → c1，再用 c1 编 B → c2 ──────────────
        c1_path = os.path.join(BUILD, "stage1_by_a.c")
        c1 = compile_with(exe_a, c1_path)
        if c1 is None:
            return 2
        print("c1 = A(stage1)      : %d bytes" % len(c1))
        diff = diff_bytes(c0, c1)
        if diff:
            ok = fail("fixpoint", diff)
        else:
            print("PASS fixpoint：c0 与 c1 逐字节相同")
        exe_b = os.path.join(BUILD,
                             "stage1_b.exe" if os.name == "nt" else "stage1_b")
        if not link(c1_path, exe_b):
            return 2
        c2_path = os.path.join(BUILD, "stage1_by_b.c")
        c2 = compile_with(exe_b, c2_path)
        if c2 is None:
            return 1
        print("c2 = B(stage1)      : %d bytes" % len(c2))
        diff = diff_bytes(c1, c2)
        if diff:
            ok = fail("stability", diff)
        else:
            print("PASS stability：c1 与 c2 逐字节相同（自举已稳定）")
        if not opts.skip_three_way:
            if not three_way(opts.filter):
                ok = False

    print()
    if ok:
        print("fixpoint: OK")
        return 0
    print("fixpoint: FAILED")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))