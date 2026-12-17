# -*- coding: utf-8 -*-
"""bootstrap.py - 生成自举版 stage1（自举链：stage0 → stage1 → stage1）。

为什么要这个脚本
----------------
`build.py` 用 **stage0**（Python 版）编译 stage1，得到的编译器是"stage0 的
产物"。stage0 冻结在 v3.34 之前的实现，**不认识 `--release`**（09 §6.1），
所以它编出来的 stage1 一定带 panic 位置插桩（每条语句一次 `nb_set_here`）。

自举链利用 v3.33 起 stage1 自己支持的能力：

    B0 = stage0( stage1 源码 )        # 引导编译器（debug，stage0 只能这样）
    B1 = B0 --release( stage1 源码 )  # 自举编译器（release，无插桩）
    B2 = B1 --release( stage1 源码 )  # 再自举一次，应与 B1 的产物一致

B1/B2 的 C 文本逐字节相同（release 链的 fixpoint），所以 B1 就是最终产物；
再往后自举不会改变任何东西。产出的 B1（默认 `build/bootstrap/nblc.exe`）就是
"自举版本"：它由 nblang 版编译器生成、且以 release 模式构建。

它比 stage0 编出来的 B0 强在哪
-----------------------------
* **没有位置插桩**：每条语句省掉一次 `nb_set_here` 调用 + 3 次 store；
* **可以用 v3.34 的 `map`**（均摊 O(1)）——那是标准的性能条款，stage0 是
  Python 实现，本来就不用这个 map；但 B1 的**源码**是 nblang 的 std，
  由 stage1 自己的前端/降级链路编译，所以自举版本吃到的是同一套最新标准；
* 自举版本以后每次 `--release` 自编译都能复现自己（fixpoint），可长期替换。

用法
----
    python bootstrap.py                      # 自举 + 验 fixpoint + 打印对比
    python bootstrap.py --from build/old/nblc  # 用指定编译器当种子（N-1 自举）
    python bootstrap.py -o build/nblc.exe    # 指定最终产物路径
    python bootstrap.py --iterations 3       # 多自举几轮（每轮都比 C 文本）
    python bootstrap.py --debug              # 自举版也用 debug 模式构建
    python bootstrap.py --keep-c             # 保留每一轮的 C
    python bootstrap.py --no-bench           # 跳过性能对比

退出码：0 成功；1 fixpoint / 模式无关性检查失败；2 构建失败。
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
STAGE1_ENTRY = os.path.join(ROOT, "stage1b", "nblc.mud")
STAGE1_ROOT = os.path.join(ROOT, "stage1b")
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


def compile_stage1(compiler, out_c, release):
    """用 compiler 编译 stage1 源码，返回 C 文本。compiler 可以是 .py 或可执行文件。"""
    argv = ([sys.executable, compiler] if compiler.endswith(".py") else [compiler])
    extra = ["--release"] if release else []
    run(argv + [STAGE1_ENTRY, "-I", STAGE1_ROOT] + extra + ["-o", out_c], quiet=True)
    with open(out_c, "rb") as f:
        return f.read()


def link(c_path, out_exe, cflags, jobs=1):
    split_dir = c_path + ".split"
    rc, err = split_c.compile_single_c(CC, cflags, c_path, [LIB], [], out_exe,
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


def time_compile(compiler, cflags, release, repeats):
    """跑 repeats 次 stage1 自编译（写 C），返回最短耗时（秒）。"""
    out_c = os.path.join(BOOT, "bench.c")
    best = None
    for _ in range(repeats):
        t = time.perf_counter()
        compile_stage1(compiler, out_c, release)
        dt = time.perf_counter() - t
        best = dt if best is None or dt < best else best
    return best


def main(argv=None):
    ap = argparse.ArgumentParser(prog="bootstrap.py",
                                 description="生成自举版 stage1（stage0 → stage1 → stage1）")
    ap.add_argument("-o", "--output", metavar="PATH",
                    help="最终自举版编译器路径（默认 build/bootstrap/nblc）")
    ap.add_argument("--cc", default=CC, help="C 编译器（默认 $CC 或 gcc）")
    ap.add_argument("--cflags", default="-std=c11 -O2",
                    help="cc 参数（默认 -std=c11 -O2）")
    ap.add_argument("-j", "--jobs", type=int, default=split_c.default_jobs(),
                    help="并行 gcc 任务数")
    ap.add_argument("--iterations", type=int, default=2, metavar="N",
                    help="自举轮数（默认 2：B1 后再自举一次验 fixpoint）")
    ap.add_argument("--debug", action="store_true",
                    help="自举版也用 debug 模式构建（默认 release）")
    ap.add_argument("--keep-c", action="store_true", help="保留各轮生成的 C")
    ap.add_argument("--bench-repeats", type=int, default=3, metavar="N",
                    help="性能对比的重复次数（默认 3，取最短）")
    ap.add_argument("--no-bench", action="store_true", help="跳过性能对比")
    ap.add_argument("--from", dest="seed", metavar="PATH",
                    help="种子编译器（默认 stage0/nblc.py）。给一个 stage1 "
                         "产物就是 N-1 自举：种子 -> mainline -> 验 fixpoint。"
                         "种子是 .py 时按 stage0 处理（不认识 --release）")
    opts = ap.parse_args(argv)

    if opts.iterations < 2:
        sys.stderr.write("bootstrap: --iterations 至少为 2（B1 之外还要验一次 fixpoint）\n")
        return 2
    self_release = not opts.debug
    cflags = opts.cflags.split()
    seed = opts.seed or STAGE0_NBLC
    if not os.path.isabs(seed):
        seed = os.path.join(ROOT, seed)
    # 允许 `--from build/old/nblc` 这种省略 .exe 的写法。
    if not os.path.isfile(seed) and exe_name("") and os.path.isfile(seed + exe_name("")):
        seed += exe_name("")
    if not os.path.isfile(seed):
        sys.stderr.write("bootstrap: no such seed compiler: %s\n" % seed)
        return 2
    # stage0 冻结在 v3.36，不认识 --release；stage1 产物认识。
    seed_is_py = seed.endswith(".py")
    seed_release = self_release and not seed_is_py

    os.makedirs(BOOT, exist_ok=True)
    output = opts.output or os.path.join(BOOT, exe_name("nblc"))
    if not os.path.isabs(output):
        output = os.path.join(ROOT, output)
    # Windows 上要把 .exe 补上：否则产出是"没有扩展名"的同名文件，
    # 而 shell 里敲 build/mainline/nblc 跑的是早就存在的 nblc.exe（旧产物），
    # 看着像"bootstrap 没生效"。--from 同理（见下）。
    if exe_name("") and not output.endswith(exe_name("")):
        output += exe_name("")

    seed_label = "stage0" if seed_is_py else os.path.basename(seed)
    print("bootstrap: %s -> stage1 -> stage1" % seed_label)
    print("  seed: %s" % seed)
    print("  release chain: %s" % ("yes" if self_release else "no (--debug)"))
    build_runtime(cflags, opts.jobs)

    # ── 引导：种子编译器编译 stage1，得到 B0 ──────────────────────────────
    #    种子是 stage0（.py）时只能 debug：它不认识 --release。
    b0_c = os.path.join(BOOT, "b0.c")
    print("\n[0] %s -> stage1 (引导编译器 B0, %s)"
          % (seed_label, "release" if seed_release else "debug"))
    c0 = compile_stage1(seed, b0_c, release=seed_release)
    b0 = link(b0_c, os.path.join(BOOT, exe_name("stage1_b0")), cflags, opts.jobs)
    print("    B0: %s  (C %d bytes)" % (b0, len(c0)))

    # ── 自举：B(k-1) 编译 stage1 → B(k)；每轮比 C 文本 ──────────────────
    previous_c = None
    previous_exe = b0
    rounds_c = []
    for k in range(1, opts.iterations + 1):
        out_c = os.path.join(BOOT, "b%d.c" % k)
        print("\n[%d] %s -> stage1 (%s)"
              % (k, "B%d" % (k - 1),
                 "release" if self_release else "debug"))
        c_text = compile_stage1(previous_exe, out_c, release=self_release)
        rounds_c.append((k, out_c, len(c_text)))
        if previous_c is not None:
            diff = first_diff(previous_c, c_text)
            if diff:
                sys.stderr.write("bootstrap: FAIL fixpoint (round %d): %s\n"
                                 % (k, diff))
                return 1
            print("    fixpoint: C 与前一轮逐字节相同")
        previous_c = c_text
        previous_exe = link(out_c, os.path.join(BOOT, exe_name("stage1_b%d" % k)),
                            cflags, opts.jobs)
        print("    B%d: %s" % (k, previous_exe))

    # ── 模式无关性：编译器自己是哪种模式编出来的，不应影响它生成什么 ────
    #    v3.38 之前这条比的是"种子的默认模式产物"，因为那时种子（stage0）
    #    与 stage1 必须逐字节一致。stage0 冻结之后 codegen 会持续演进，种子的
    #    产物与新编译器**应该**不同（种子只要求"能编、能自举"，见
    #    tools/anchor.py 的 chain），所以改成：同一个编译器的 C 源码，分别用
    #    release 与默认模式编出来，两者的产物必须一致。
    default_c = os.path.join(BOOT, "default_by_final.c")
    print("\n[*] 模式无关性：默认模式构建的自举版 vs release 模式构建的自举版")
    alt_exe = link(out_c, os.path.join(BOOT, exe_name("stage1_default")),
                   [f for f in cflags if f != "--release"], opts.jobs)
    final_c = compile_stage1(previous_exe, default_c, release=False)
    alt_c = compile_stage1(alt_exe, default_c + ".alt", release=False)
    diff = first_diff(alt_c, final_c)
    if diff:
        sys.stderr.write("bootstrap: FAIL mode-independence: %s\n" % diff)
        return 1
    print("    ok：两种构建模式的 C 逐字节相同")

    # ── 产出最终自举版 ────────────────────────────────────────────────
    os.makedirs(os.path.dirname(os.path.abspath(output)), exist_ok=True)
    # copyfile 不搬权限位：在 Unix 上产出会是 0644，装完直接跑就 Permission
    # denied。用 copy2 保住权限，再显式补执行位（Windows 上是空操作）。
    shutil.copy2(previous_exe, output)
    try:
        os.chmod(output, os.stat(output).st_mode | 0o111)
    except OSError:
        pass
    print("\nfinal: %s (%d bytes)" % (output, os.path.getsize(output)))

    # ── 性能对比：B0（stage0 产物，debug）vs 自举版 ────────────────────
    if not opts.no_bench:
        print("\nbenchmark: 用两个编译器各自编译 stage1 源码（取 %d 次最短）"
              % opts.bench_repeats)
        t0 = time_compile(b0, cflags, release=False, repeats=opts.bench_repeats)
        t1 = time_compile(output, cflags, release=self_release,
                          repeats=opts.bench_repeats)
        # 自举版的默认模式（debug 产物）用于和 B0 同条件比较；
        # release 产物的编译速度单独列一行，因为两种模式不可比（04 §8）。
        t1_default = time_compile(output, cflags, release=False,
                                  repeats=opts.bench_repeats)
        print("    B0   (stage0->stage1, debug C) : %.3f s" % t0)
        print("    final 自举版, 默认(debug C)    : %.3f s" % t1_default)
        print("    final 自举版, --release        : %.3f s" % t1)
        if t1 > 0:
            print("    B0 / final --release           : %.2fx"
                  % (t0 / t1))
        if t1_default > 0:
            print("    B0 / final 同模式(debug)       : %.2fx"
                  "（应≈1，差异是噪声）" % (t0 / t1_default))
        print("    size: B0 %d bytes, final %d bytes"
              % (os.path.getsize(b0), os.path.getsize(output)))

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