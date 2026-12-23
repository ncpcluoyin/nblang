# -*- coding: utf-8 -*-
"""bootstrap.py - 生成 stage2 自举版编译器（stage1b 引导 → stage2 → stage2）。

自举链：

    seed = stage1b/seed/nblc.c（或 --from 指定的 stage1b 编译器）
    B0 = seed( stage2/nblc.mud )       # 引导编译器（stage1b 编出的 stage2）
    B1 = B0( stage2/nblc.mud )         # 自举编译器；产物默认 build/bootstrap/nblc

这个脚本只负责“构建/自举”并产出可用编译器，不做 fixpoint、回归或形状验证。
验证脚本统一放在 tests/ 下（例如 tests/bootstrap_new.py）。

用法：

    python bootstrap.py                         # stage1b seed -> B0 -> B1
    python bootstrap.py --from stage1b/bin/nblc # 指定 stage1b 编译器
    python bootstrap.py -o build/nblc.exe        # 指定最终产物路径
    python bootstrap.py --debug                 # 使用 debug 模式构建
    python bootstrap.py --keep-c                # 保留生成的 C
    python bootstrap.py --no-bench              # 跳过性能对比

退出码：0 成功；2 构建失败。
"""

import argparse
import os
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import split_c  # noqa: E402
STAGE0_NBLC = os.path.join(ROOT, "stage0", "nblc.py")
STAGE1B_ENTRY = os.path.join(ROOT, "stage1b", "nblc.mud")
STAGE1B_ROOT = os.path.join(ROOT, "stage1b")
STAGE2_ENTRY = os.path.join(ROOT, "stage2", "nblc.mud")
STAGE2_ROOT = os.path.join(ROOT, "stage2")
STAGE1B_SEED_C = os.path.join(ROOT, "stage1b", "seed", "nblc.c")
BUILD = os.path.join(ROOT, "build")
BOOT = os.path.join(BUILD, "bootstrap")
RUNTIME_DIR = os.path.join(ROOT, "runtime")
RUNTIME_SRCS = sorted(
    os.path.join(RUNTIME_DIR, name)
    for name in os.listdir(RUNTIME_DIR)
    if name.startswith("nbrt_") and name.endswith(".c"))
LIB = os.path.join(BUILD, "libnbrt.a")

CC = os.environ.get("CC", "gcc")
AR = os.environ.get("AR", "ar")


def exe_name(stem):
    return stem + (".exe" if os.name == "nt" else "")


def run(argv, cwd=ROOT, quiet=False):
    proc = subprocess.run(argv, cwd=cwd, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE)
    if proc.returncode != 0:
        sys.stderr.write("bootstrap: command failed (%d): %s\n"
                         % (proc.returncode, " ".join(argv)))
        sys.stderr.write(proc.stdout.decode("utf-8", "replace"))
        sys.stderr.write(proc.stderr.decode("utf-8", "replace"))
        raise SystemExit(2)
    if not quiet and proc.stdout:
        sys.stderr.write(proc.stdout.decode("utf-8", "replace"))
    return proc


def build_runtime(cflags, jobs=1):
    """把 runtime/nbrt_*.c 编成 build/libnbrt.a（并行编译）。"""
    os.makedirs(BUILD, exist_ok=True)
    rc, err, objs = split_c.compile_objects(CC, cflags, RUNTIME_SRCS, BUILD,
                                           jobs=jobs)
    if rc != 0:
        sys.stderr.write("bootstrap: runtime cc failed (%d)\n%s\n" % (rc, err))
        raise SystemExit(2)
    if os.path.isfile(LIB):
        os.remove(LIB)
    run([AR, "rcs", LIB] + objs, quiet=True)


def compile_source(compiler, entry, include, out_c, release):
    """用 compiler 编译源码，返回 C 文本。compiler 可以是 .py 或可执行文件。"""
    argv = ([sys.executable, compiler] if compiler.endswith(".py") else [compiler])
    extra = ["--release"] if release else []
    run(argv + [entry, "-I", include] + extra + ["-o", out_c], quiet=True)
    with open(out_c, "rb") as f:
        return f.read()


def compile_stage1(compiler, out_c, release):
    return compile_source(compiler, STAGE1B_ENTRY, STAGE1B_ROOT, out_c, release)


def compile_stage2(compiler, out_c, release):
    return compile_source(compiler, STAGE2_ENTRY, STAGE2_ROOT, out_c, release)


def build_stage1b_from_seed(out_exe, cflags, jobs=1):
    """用仓库内提交的 stage1b C 种子直接编出 bootstrap 编译器。

    不依赖 stage0/Python。只有种子缺失时才退回旧 stage0 路径。
    """
    if not os.path.isfile(STAGE1B_SEED_C):
        return None
    with open(STAGE1B_SEED_C, "rb") as f:
        out_c = os.path.join(BOOT, "stage1b_seed.c")
        with open(out_c, "wb") as g:
            g.write(f.read())
    link(out_c, out_exe, cflags, jobs)
    return out_exe


def link(c_path, out_exe, cflags, jobs=1):
    split_dir = c_path + ".split"
    # link() 允许被单独调用（例如 build_stage1b_from_seed）；此时先用
    # RUNTIME_SRCS 动态生成对象列表，避免依赖 build_runtime() 的调用顺序。
    objs = []
    for src in RUNTIME_SRCS:
        obj = os.path.join(BUILD, os.path.basename(src)[:-2] + ".o")
        if not os.path.isfile(obj):
            rc0, err0, made = split_c.compile_objects(CC, cflags, [src], BUILD, jobs=1)
            if rc0 != 0:
                sys.stderr.write("bootstrap: runtime cc failed (%d): %s\n" % (rc0, err0))
                raise SystemExit(2)
            objs.extend(made)
        else:
            objs.append(obj)
    rc, err = split_c.compile_single_c(CC, cflags, c_path, objs, [], out_exe,
                                       split_dir=split_dir, jobs=jobs)
    shutil.rmtree(split_dir, ignore_errors=True)
    if rc != 0:
        sys.stderr.write("bootstrap: link failed (%d): %s\n%s\n"
                         % (rc, c_path, err))
        raise SystemExit(2)
    return out_exe


def first_diff(a, b):
    if a == b:
        return None
    limit = min(len(a), len(b))
    for i in range(limit):
        if a[i] != b[i]:
            return "byte %d: %r vs %r" % (i, a[i:i + 40], b[i:i + 40])
    if len(a) < len(b):
        return "extra bytes: %r" % (b[len(a):][:60],)
    return "missing bytes: %r" % (a[len(b):][:60],)


def time_compile(compiler, cflags, release, repeats, entry=STAGE2_ENTRY, include=STAGE2_ROOT):
    """跑 repeats 次自编译（写 C），返回最短耗时（秒）。"""
    out_c = os.path.join(BOOT, "bench.c")
    best = None
    for _ in range(repeats):
        t = time.perf_counter()
        compile_source(compiler, entry, include, out_c, release)
        dt = time.perf_counter() - t
        best = dt if best is None or dt < best else best
    return best


def main(argv=None):
    ap = argparse.ArgumentParser(prog="bootstrap.py",
                                 description="生成自举版编译器（stage2 主线，stage1b 引导）")
    ap.add_argument("-o", "--output", metavar="PATH",
                    help="最终自举版编译器路径（默认 build/bootstrap/nblc）")
    ap.add_argument("--cc", default=CC, help="C 编译器（默认 $CC 或 gcc）")
    ap.add_argument("--cflags", default="-std=c11 -O2",
                    help="cc 参数（默认 -std=c11 -O2）")
    ap.add_argument("-j", "--jobs", type=int, default=split_c.default_jobs(),
                    help="并行 gcc 任务数")
    ap.add_argument("--from", dest="seed", metavar="PATH",
                    help="引导编译器（默认 stage1b/bin/nblc；也可指定 stage1b C 种子）")
    ap.add_argument("--debug", action="store_true",
                    help="自举版也用 debug 模式构建（默认 release）")
    ap.add_argument("--keep-c", action="store_true", help="保留生成的 C")
    ap.add_argument("--no-bench", action="store_true", help="跳过性能对比")
    ap.add_argument("--skip-stage1b-build", action="store_true",
                    help="不尝试用 stage1b/seed/nblc.c 重建引导编译器")
    opts = ap.parse_args(argv)

    self_release = not opts.debug
    cflags = opts.cflags.split()
    seed = opts.seed
    if seed is None:
        seed = os.path.join(ROOT, "stage1b", "bin", exe_name("nblc"))
    elif not os.path.isabs(seed):
        seed = os.path.join(ROOT, seed)
    if not os.path.isfile(seed) and exe_name("") and os.path.isfile(seed + exe_name("")):
        seed += exe_name("")
    if not os.path.isfile(seed):
        sys.stderr.write("bootstrap: no such bootstrap compiler: %s\n" % seed)
        return 2
    if not os.path.isfile(STAGE2_ENTRY):
        sys.stderr.write("bootstrap: missing %s\n" % STAGE2_ENTRY)
        return 2

    os.makedirs(BOOT, exist_ok=True)
    if not opts.skip_stage1b_build and opts.seed is None and os.path.isfile(STAGE1B_SEED_C):
        # 有提交的 C 种子时优先从种子重建 stage1b，避免依赖旧的预编译产物。
        seed1b = os.path.join(BOOT, exe_name("stage1b_seed"))
        build_stage1b_from_seed(seed1b, cflags, opts.jobs)
        seed = seed1b

    output = opts.output or os.path.join(BOOT, exe_name("nblc"))
    if not os.path.isabs(output):
        output = os.path.join(ROOT, output)
    if exe_name("") and not output.endswith(exe_name("")):
        output += exe_name("")
    os.makedirs(os.path.dirname(os.path.abspath(output)), exist_ok=True)

    build_runtime(cflags, opts.jobs)
    seed_label = os.path.basename(seed)
    print("bootstrap: %s -> stage2" % seed_label)
    print("  seed: %s" % seed)
    print("  source: %s" % STAGE2_ENTRY)
    print("  release chain: %s" % ("yes" if self_release else "no (--debug)"))

    # 引导：用 stage1b 编 stage2 得到 B0；之后 B0 编 stage2 得到自举版。
    b0_c = os.path.join(BOOT, "stage2_b0.c")
    print("\n[0] %s -> stage2 (引导编译器 B0, %s)"
          % (seed_label, "release" if self_release else "debug"))
    c0 = compile_stage2(seed, b0_c, release=self_release)
    b0 = link(b0_c, os.path.join(BOOT, exe_name("stage2_b0")), cflags, opts.jobs)
    print("    B0: %s  (C %d bytes)" % (b0, len(c0)))

    # stage2 自编译得到最终编译器；bootstrap.py 只负责编出产物，不做回归验证。
    b1_c = os.path.join(BOOT, "stage2_b1.c")
    print("\n[1] B0 -> stage2 (%s)" % ("release" if self_release else "debug"))
    c1 = compile_stage2(b0, b1_c, release=self_release)
    b1 = link(b1_c, os.path.join(BOOT, exe_name("stage2_b1")), cflags, opts.jobs)
    print("    B1: %s  (C %d bytes)" % (b1, len(c1)))

    # bootstrap 本身只负责构建；这里保留第二轮自编译作为链的稳定性确认，
    # 它不代替 tests/ 中的回归/形状验证。
    b2_c = os.path.join(BOOT, "stage2_b2.c")
    print("\n[2] B1 -> stage2 (%s)" % ("release" if self_release else "debug"))
    c2 = compile_stage2(b1, b2_c, release=self_release)
    b2 = link(b2_c, os.path.join(BOOT, exe_name("stage2_b2")), cflags, opts.jobs)
    print("    B2: %s  (C %d bytes)" % (b2, len(c2)))
    if c1 != c2:
        sys.stderr.write("bootstrap: FAIL self-bootstrap fixpoint (B1 C %d vs B2 C %d)\n"
                         % (len(c1), len(c2)))
        return 1

    shutil.copy2(b2, output)
    try:
        os.chmod(output, os.stat(output).st_mode | 0o111)
    except OSError:
        pass
    print("\nfinal: %s (%d bytes)" % (output, os.path.getsize(output)))

    if not opts.no_bench:
        print("\nbenchmark: 用两个编译器各自编译 stage2 源码（取 3 次最短）")
        t0 = time_compile(b0, cflags, release=self_release, repeats=3, entry=STAGE2_ENTRY, include=STAGE2_ROOT)
        t1 = time_compile(output, cflags, release=self_release, repeats=3, entry=STAGE2_ENTRY, include=STAGE2_ROOT)
        print("    B0   : %.3f s" % t0)
        print("    final: %.3f s" % t1)
        if t1 > 0:
            print("    B0 / final: %.2fx" % (t0 / t1))

    if not opts.keep_c:
        for name in os.listdir(BOOT):
            if name.endswith(".c") or name.endswith(".c.libs"):
                try:
                    os.remove(os.path.join(BOOT, name))
                except OSError:
                    pass
    print("\nbootstrap: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))