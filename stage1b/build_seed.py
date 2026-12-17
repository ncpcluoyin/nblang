# -*- coding: utf-8 -*-
"""build_seed.py - 直接用提交的 C 种子构建 stage1b 编译器。

不经过 stage0、不需要 nblang 编译器：
    cc -std=c11 -O2 stage1b/seed/nblc.c runtime/nbrt_*.c -lm -o stage1b/bin/nblc
"""
import glob
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SEED_C = os.path.join(ROOT, "stage1b", "seed", "nblc.c")
RUNTIME = sorted(glob.glob(os.path.join(ROOT, "runtime", "nbrt_*.c")))


def exe_name(stem):
    return stem + (".exe" if os.name == "nt" else "")


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    cc = os.environ.get("CC", "gcc")
    out = os.path.join(ROOT, "stage1b", "bin", exe_name("nblc"))
    i = 0
    while i < len(argv):
        if argv[i] == "--cc" and i + 1 < len(argv):
            cc = argv[i + 1]
            i += 2
        elif argv[i] in ("-o", "--output") and i + 1 < len(argv):
            out = argv[i + 1]
            i += 2
        else:
            sys.stderr.write("build_seed.py: unknown argument: %s\n" % argv[i])
            return 2
    if not os.path.isfile(SEED_C):
        sys.stderr.write("build_seed.py: missing %s\n" % SEED_C)
        return 1
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    cmd = [cc, "-std=c11", "-O2", SEED_C] + RUNTIME
    if os.name != "nt":
        cmd.append("-lm")
    cmd += ["-o", out]
    rc = subprocess.call(cmd)
    if rc == 0:
        sys.stderr.write("build_seed.py: wrote %s\n" % out)
    return rc


if __name__ == "__main__":
    sys.exit(main())
