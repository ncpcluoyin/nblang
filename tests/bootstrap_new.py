# -*- coding: utf-8 -*-
"""bootstrap_new.py - stage2 新语法主线自举回归。

流程：
  1. 用 stage1b 编译器（默认 stage1b/bin/nblc）编译 stage2/nblc.mud -> self1.c
  2. 用 cc 把 self1.c + runtime 编成 bootstrap_new/nblc1
  3. 用 nblc1 再编译 stage2/nblc.mud -> self2.c
  4. 校验 self1.c == self2.c（fixpoint），不一致打印首个差异字节

用法：
    python tests/bootstrap_new.py
    python tests/bootstrap_new.py --compiler stage1b/bin/nblc.exe
    python tests/bootstrap_new.py --source stage2/nblc.mud
"""
import argparse
import glob
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def exe(stem):
    return stem + (".exe" if os.name == "nt" else "")


def run(cmd):
    return subprocess.call(cmd, cwd=ROOT)


def compile_source(compiler, source, include_dir, out_c):
    cmd = [compiler, source, "-I", include_dir, "--release", "-o", out_c]
    return run(cmd)


def build_c(c_file, out_exe, cc):
    runtime = sorted(glob.glob(os.path.join(ROOT, "runtime", "nbrt_*.c")))
    cmd = [cc, "-std=c11", "-O3", "-flto", c_file] + runtime
    if os.name != "nt":
        cmd.append("-lm")
    cmd += ["-o", out_exe]
    return run(cmd)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tests/bootstrap_new.py")
    ap.add_argument("--compiler", default=None,
                    help="stage1b bootstrap compiler (default stage1b/bin/nblc)")
    ap.add_argument("--source", default=os.path.join("stage2", "nblc.mud"))
    ap.add_argument("--include", default="stage2")
    ap.add_argument("--cc", default=os.environ.get("CC", "gcc"))
    ap.add_argument("--keep", action="store_true",
                    help="keep intermediate C/exe in build/bootstrap_new")
    ap.add_argument("--build-dir", default=os.path.join("build", "bootstrap_new"))
    opts = ap.parse_args(argv)

    comp = opts.compiler
    if comp is None:
        comp = os.path.join("stage1b", "bin", exe("nblc"))
    if not os.path.isfile(os.path.join(ROOT, comp)):
        sys.stderr.write("bootstrap_new: missing bootstrap compiler: %s\n" % comp)
        return 2
    if not os.path.isfile(os.path.join(ROOT, opts.source)):
        sys.stderr.write("bootstrap_new: missing source: %s\n" % opts.source)
        return 2

    outdir = os.path.join(ROOT, opts.build_dir)
    os.makedirs(outdir, exist_ok=True)
    # 产物放在 stage2/bin/ 下，保证 compiler_root() 能定位到 stage2 与仓库根。
    bindir = os.path.join(ROOT, "stage2", "bin")
    os.makedirs(bindir, exist_ok=True)
    c1 = os.path.join(outdir, "self1.c")
    c2 = os.path.join(outdir, "self2.c")
    n1 = os.path.join(bindir, exe("nblc1"))
    n2 = os.path.join(bindir, exe("nblc2"))

    print("bootstrap_new: stage1b -> self1.c")
    rc = compile_source(comp, opts.source, opts.include, c1)
    if rc != 0:
        sys.stderr.write("bootstrap_new: compile self1 failed (rc=%d)\n" % rc)
        return 1
    print("bootstrap_new: cc self1.c -> nblc1")
    rc = build_c(c1, n1, opts.cc)
    if rc != 0:
        sys.stderr.write("bootstrap_new: build self1 failed (rc=%d)\n" % rc)
        return 1
    print("bootstrap_new: nblc1 -> self2.c")
    rc = compile_source(n1, opts.source, opts.include, c2)
    if rc != 0:
        sys.stderr.write("bootstrap_new: compile self2 failed (rc=%d)\n" % rc)
        return 1
    print("bootstrap_new: verify fixpoint self1.c == self2.c")
    with open(c1, "rb") as f:
        a = f.read()
    with open(c2, "rb") as f:
        b = f.read()
    if a != b:
        limit = min(len(a), len(b))
        pos = 0
        while pos < limit and a[pos] == b[pos]:
            pos += 1
        sys.stderr.write(
            "bootstrap_new: FAIL fixpoint at byte %d (len %d vs %d): %r vs %r\n"
            % (pos, len(a), len(b), a[pos:pos+24], b[pos:pos+24]))
        return 1
    print("bootstrap_new: PASS fixpoint (%d bytes)" % len(a))
    if not opts.keep:
        # keep files for debugging on Windows unless user asks cleanup later
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
