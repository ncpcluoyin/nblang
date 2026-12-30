# -*- coding: utf-8 -*-
"""bootstrap.py - nblang 统一自举与 seed 维护脚本。

默认流程：
  1. 若未指定 --from/--compiler，则优先使用 stage1b/bin/nblc（缺失或指定
     --rebuild-seed 时由 stage1b/seed/nblc.c + runtime/nbrt_*.c 重建）
  2. 用引导编译器编译 stage2/nblc.mud -> build/bootstrap/self1.c
  3. 用 C 编译器链接 self1.c + runtime/nbrt_*.c -> stage2/bin/nblc1(.exe)
  4. 用 stage2/bin/nblc1 编译 stage2/nblc.mud -> build/bootstrap/self2.c
  5. 校验 self1.c == self2.c（fixpoint），失败时打印首个差异字节

常用命令：
    python3 bootstrap.py                             # 默认自举并校验 fixpoint
    python3 bootstrap.py --from build/nblc1_prev.exe # 用指定编译器自举
    python3 bootstrap.py --rebuild-seed              # 强制从 seed 重建 stage1b 再自举
    python3 bootstrap.py --update-seed               # 通过 fixpoint 后更新 seed 并重建 stage1b
    python3 bootstrap.py --debug                     # 不传 --release
    python3 bootstrap.py --bench                     # 额外跑自编译耗时对比
    python3 bootstrap.py -o build/nblc.exe           # 额外复制最终二进制到指定路径

退出码：0 成功；1 fixpoint 失败；2 参数/构建错误。
"""

import argparse
import glob
import os
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
STAGE1B_SEED_C = os.path.join(ROOT, "stage1b", "seed", "nblc.c")
STAGE1B_BIN_DIR = os.path.join(ROOT, "stage1b", "bin")
STAGE2_ENTRY = os.path.join(ROOT, "stage2", "nblc.mud")
STAGE2_ROOT = os.path.join(ROOT, "stage2")
STAGE2_BIN_DIR = os.path.join(STAGE2_ROOT, "bin")
BUILD_BOOT = os.path.join(ROOT, "build", "bootstrap")
RUNTIME_DIR = os.path.join(ROOT, "runtime")


def exe_name(stem):
    return stem + (".exe" if os.name == "nt" else "")


def resolve_path(path):
    return path if os.path.isabs(path) else os.path.join(ROOT, path)


def runtime_sources():
    return sorted(glob.glob(os.path.join(RUNTIME_DIR, "nbrt_*.c")))


def run(cmd, label):
    proc = subprocess.run(cmd, cwd=ROOT)
    if proc.returncode != 0:
        sys.stderr.write("bootstrap: %s failed (rc=%d)\n" % (label, proc.returncode))
        raise SystemExit(2)


def compile_mud(compiler, source, include_dir, out_c, release=True):
    cmd = [compiler, source, "-I", include_dir]
    if release:
        cmd.append("--release")
    cmd += ["-o", out_c]
    run(cmd, "compile %s" % os.path.basename(out_c))


def link_c(cc, c_file, out_exe, cflags):
    os.makedirs(os.path.dirname(os.path.abspath(out_exe)), exist_ok=True)
    cmd = [cc] + cflags + ["-I", RUNTIME_DIR, c_file] + runtime_sources()
    cmd += ["-lm", "-o", out_exe]
    run(cmd, "link %s" % os.path.basename(out_exe))


def first_diff(a, b):
    limit = min(len(a), len(b))
    for i in range(limit):
        if a[i] != b[i]:
            return i, a[i:i + 24], b[i:i + 24]
    return limit, a[limit:limit + 24], b[limit:limit + 24]


def bench_compile(compiler, source, include_dir, out_c, release, repeats=3):
    best = None
    for _ in range(repeats):
        t0 = time.perf_counter()
        compile_mud(compiler, source, include_dir, out_c, release=release)
        dt = time.perf_counter() - t0
        best = dt if best is None or dt < best else best
    return best


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="bootstrap.py",
        description="nblang 统一自举脚本（构建 stage2、校验 fixpoint、可选更新 seed）",
    )
    ap.add_argument("--from", "--compiler", dest="compiler", default=None,
                    metavar="PATH", help="指定引导编译器（默认 stage1b/bin/nblc）")
    ap.add_argument("--source", default=os.path.join("stage2", "nblc.mud"),
                    help="编译器入口源码（默认 stage2/nblc.mud）")
    ap.add_argument("--include", default="stage2",
                    help="模块搜索路径 -I（默认 stage2）")
    ap.add_argument("--cc", default=os.environ.get("CC", "gcc"),
                    help="C 编译器（默认 $CC 或 gcc）")
    ap.add_argument("--cflags", default=None,
                    help="传给 cc 的编译参数（默认 release: -std=c99 -O3 -flto；debug: -std=c99 -O2）")
    ap.add_argument("-o", "--output", default=None, metavar="PATH",
                    help="除 stage2/bin/nblc1 外，额外复制一份最终二进制到 PATH")
    ap.add_argument("--build-dir", default=os.path.join("build", "bootstrap"),
                    help="中间 C 文件目录（默认 build/bootstrap）")
    ap.add_argument("--debug", action="store_true",
                    help="使用 debug 模式（不传 --release）")
    ap.add_argument("--rebuild-seed", action="store_true",
                    help="强制从 stage1b/seed/nblc.c 重新编译 stage1b/bin/nblc")
    ap.add_argument("--update-seed", action="store_true",
                    help="fixpoint 通过后，将 self2.c 写回 stage1b/seed/nblc.c 并重建 stage1b/bin/nblc")
    ap.add_argument("--bench", action="store_true",
                    help="自举成功后对引导编译器与新产物做 3 次取最优自编译计时")
    ap.add_argument("--keep-c", action="store_true",
                    help="保留 build/bootstrap 下的中间 C 文件（默认保留 self1.c/self2.c 便于对比）")
    ap.add_argument("--clean-c", action="store_true",
                    help="成功后清理中间 C 文件")
    opts = ap.parse_args(argv)

    release = not opts.debug
    if opts.cflags is not None:
        cflags = opts.cflags.split()
    elif release:
        cflags = ["-std=c99", "-O3", "-flto"]
    else:
        cflags = ["-std=c99", "-O2"]

    source = resolve_path(opts.source)
    include_dir = resolve_path(opts.include)
    build_dir = resolve_path(opts.build_dir)
    os.makedirs(build_dir, exist_ok=True)
    os.makedirs(STAGE2_BIN_DIR, exist_ok=True)

    if not os.path.isfile(source):
        sys.stderr.write("bootstrap: missing source: %s\n" % source)
        return 2

    # 1. 准备引导编译器
    if opts.compiler is not None:
        seed_bin = resolve_path(opts.compiler)
        if not os.path.isfile(seed_bin) and exe_name("") and os.path.isfile(seed_bin + exe_name("")):
            seed_bin += exe_name("")
    else:
        seed_bin = os.path.join(STAGE1B_BIN_DIR, exe_name("nblc"))
        if opts.rebuild_seed or not os.path.isfile(seed_bin):
            if not os.path.isfile(STAGE1B_SEED_C):
                sys.stderr.write("bootstrap: missing seed C file: %s\n" % STAGE1B_SEED_C)
                return 2
            print("bootstrap: seed -> stage1b/bin/%s" % exe_name("nblc"))
            link_c(opts.cc, STAGE1B_SEED_C, seed_bin, ["-std=c99", "-O2", "-w"])

    if not os.path.isfile(seed_bin):
        sys.stderr.write("bootstrap: missing bootstrap compiler: %s\n" % seed_bin)
        return 2

    c1 = os.path.join(build_dir, "self1.c")
    c2 = os.path.join(build_dir, "self2.c")
    n1 = os.path.join(STAGE2_BIN_DIR, exe_name("nblc1"))

    # 2. 引导编译器 -> self1.c -> stage2/bin/nblc1 -> self2.c
    print("bootstrap: %s -> self1.c (%s)"
          % (os.path.relpath(seed_bin, ROOT), "release" if release else "debug"))
    compile_mud(seed_bin, source, include_dir, c1, release=release)

    print("bootstrap: cc self1.c -> %s (%s)"
          % (os.path.relpath(n1, ROOT), " ".join(cflags)))
    link_c(opts.cc, c1, n1, cflags)

    print("bootstrap: nblc1 -> self2.c")
    compile_mud(n1, source, include_dir, c2, release=release)

    # 3. 校验 fixpoint
    print("bootstrap: verify fixpoint self1.c == self2.c")
    with open(c1, "rb") as f:
        a = f.read()
    with open(c2, "rb") as f:
        b = f.read()
    if a != b:
        pos, sa, sb = first_diff(a, b)
        sys.stderr.write(
            "bootstrap: FAIL fixpoint at byte %d (len %d vs %d): %r vs %r\n"
            % (pos, len(a), len(b), sa, sb)
        )
        return 1
    print("bootstrap: PASS fixpoint (%d bytes)" % len(a))

    # 4. 可选：额外复制输出
    if opts.output is not None:
        out_path = resolve_path(opts.output)
        if exe_name("") and not out_path.endswith(exe_name("")):
            out_path += exe_name("")
        os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
        shutil.copy2(n1, out_path)
        print("bootstrap: copied -> %s" % os.path.relpath(out_path, ROOT))

    # 5. 可选：更新 C 种子并重建 stage1b/bin/nblc
    if opts.update_seed:
        shutil.copy2(c2, STAGE1B_SEED_C)
        stage1b_bin = os.path.join(STAGE1B_BIN_DIR, exe_name("nblc"))
        print("bootstrap: update seed -> %s (%d bytes)"
              % (os.path.relpath(STAGE1B_SEED_C, ROOT), len(b)))
        link_c(opts.cc, STAGE1B_SEED_C, stage1b_bin, ["-std=c99", "-O2", "-w"])
        print("bootstrap: rebuilt %s" % os.path.relpath(stage1b_bin, ROOT))

    # 6. 可选：简单性能对比
    if opts.bench:
        bench_c = os.path.join(build_dir, "bench.c")
        t0 = bench_compile(seed_bin, source, include_dir, bench_c, release=release)
        t1 = bench_compile(n1, source, include_dir, bench_c, release=release)
        print("bootstrap: bench seed=%.3fs  nblc1=%.3fs  speedup=%.2fx"
              % (t0, t1, (t0 / t1) if t1 > 0 else 0.0))

    if opts.clean_c:
        for p in (c1, c2, os.path.join(build_dir, "bench.c")):
            if os.path.isfile(p):
                os.remove(p)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
