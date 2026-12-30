# -*- coding: utf-8 -*-
"""tools/prof.py - 编译器的采样剖析器（自己实现的，因为这台机器上没 perf）。

背景：v3.36 的帧优化就是靠它定位的——先用它找出 `nb_scope_new` 31%、
`nb_str` 11.6%、`nb_field` 11.3%，才发现"编译器的时间大头是给不存在的名字
分配内存"，而不是解析或生成。

两条实现，按平台自动选：

* **posix 模式**（默认在 Linux/macOS/Android-Termux）：往被测程序里链一个极小的
  shim（`tools/prof_shim.c`），它用 `setitimer(ITIMER_PROF)` 每 200 µs 收一次
  SIGPROF，把 `ucontext` 里的 PC 记进静态数组；退出时把 (基址, 每个 PC) 追加
  写进文本文件。本脚本用 `nm -S --defined-only` 建符号区间表把样本落回函数。
* **winsample 模式**（默认在 Windows，或 `--winsample`）：watch 线程每 1 ms
  挂起主线程读 RIP。统计式，没有被调用开销放大；只要机器码是 -O2 的，热点
  占比就和 POSIX 那条路可比。（POSIX 的 SIGPROF 在这个平台上不存在，gprof
  的采样在 MSYS2 上实测采不到样本，所以单独写了一份。）
* **trace 模式**（`--trace`）：用
  `-finstrument-functions` 编 runtime + 生成的 C，链 `tools/prof_trace.c`；
  每个函数进出各记一次 `timespec_get`，影子栈算出**自用时间**与调用次数。
  纯 C11，Windows/macOS/Linux 都能跑，但每次调用两次取时 → 整体慢 3~5 倍，
  所以**只看占比**。
* `--gprof` 没做成默认：MSYS2/ucrt64 的 gprof 采样实测采不到样本（连空转程序
  都是空表），留着只会误导。

为什么要"基址"：产物默认是 PIE，运行期地址每次不同；shim 用 `dladdr` 拿到
可执行文件的加载基址，本脚本减掉它以后再和 `nm` 的静态地址对齐。

用法：

    python tools/prof.py                             # 剖析 stage1 自编译（默认）
    python tools/prof.py --runs 10                   # 多跑几轮，样本更多更稳
    python tools/prof.py --input std/core/string.mud # 换输入
    python tools/prof.py --bin build/old/nblc --no-build
    python tools/prof.py --rss                       # 顺带量峰值 RSS
    python tools/prof.py --mode posix                # POSIX：SIGPROF 采样
    python tools/prof.py --mode winsample            # Windows：挂起主线程读 RIP
    python tools/prof.py --mode trace                # 跨平台：-finstrument-functions

注意：

* 只统计**用户态 CPU 时间**（ITIMER_PROF），I/O 等待不计入；这对编译器是合适的。
* 采样率取决于平台（Android 上实测约 4.6 ms 一次，比请求的 200 µs 粗得多），
  所以样本数靠 `--runs` 堆，不用追求单轮精度。
* `nb_*` 里的 `static inline`（`nb_add`、`nb_field_c`……）会被内联进 `fn_*`，
  它们的耗时算在调用者头上——这是对的，profile 要的就是"钱花在哪儿"。
* 想看调用次数而不是时间，另有一个笨办法：复制一份 runtime、在热点函数里加
  计数器 + `__attribute__((destructor))` 转储。v3.36 那次就是这么得到
  "2200 万次建块 / 2.19 GB arena"的（见 spec/changelog.md v3.36）。
"""

import argparse
import bisect
import collections
import os
import signal
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOLS = os.path.join(ROOT, "tools")
SHIM_SRC = os.path.join(TOOLS, "prof_shim.c")
SHIM_OBJ = os.path.join(ROOT, "build", "prof_shim.o")
SAMPLES = os.path.join(ROOT, "build", "prof.samples")

CC = os.environ.get("CC", "gcc")
CFLAGS = ["-std=c99", "-O2"]


def run(argv, **kwargs):
    proc = subprocess.run(argv, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, **kwargs)
    if proc.returncode != 0:
        sys.stderr.write("prof: command failed (%d): %s\n"
                         % (proc.returncode, " ".join(argv)))
        sys.stderr.write(proc.stderr.decode("utf-8", "replace")[-2000:])
        raise SystemExit(2)
    return proc


def build_shim():
    os.makedirs(os.path.dirname(SHIM_OBJ), exist_ok=True)
    if (os.path.isfile(SHIM_OBJ)
            and os.path.getmtime(SHIM_OBJ) > os.path.getmtime(SHIM_SRC)):
        return SHIM_OBJ
    run([CC] + CFLAGS + ["-fPIC", "-c", SHIM_SRC, "-o", SHIM_OBJ])
    return SHIM_OBJ


def build_instrumented(nblc, source, out_exe, cflags, release):
    """用 nblc 把 stage1 编成 C，再链上 shim 与 libnbrt.a。

    release 只在编译器认识 --release 时给（stage0 冻结版不认识）。
    """
    build = os.path.join(ROOT, "build")
    for name in ("nbrt_core", "nbrt_data", "nbrt_ffi", "nbrt_io",
                 "nbrt_value", "nbrt_gc"):
        obj = os.path.join(build, name + ".o")
        src = os.path.join(ROOT, "runtime", name + ".c")
        if not os.path.isfile(obj) or os.path.getmtime(obj) < os.path.getmtime(src):
            run([CC] + cflags + ["-g", "-c", src, "-o", obj])
    c_path = os.path.join(build, "prof_stage1.c")
    argv = ([sys.executable, nblc] if nblc.endswith(".py") else [nblc])
    root = INCLUDE_ROOT if not nblc.endswith(".py") else os.path.join(ROOT, "stage0")
    run(argv + [source, "-I", root] + (["--release"] if release else [])
        + ["-o", c_path])
    objs = [os.path.join(build, name + ".o")
            for name in ("nbrt_core", "nbrt_data", "nbrt_ffi", "nbrt_io",
                         "nbrt_value", "nbrt_gc")]
    run([CC] + cflags + [c_path, build_shim()] + objs + ["-lm", "-ldl",
                                                         "-o", out_exe])
    return out_exe


def collect(binary, input_path, runs):
    """跑 runs 轮，把样本追加写进 SAMPLES；返回 (样本数, 峰值 RSS MB 或 None)。"""
    if os.path.isfile(SAMPLES):
        os.remove(SAMPLES)
    env = dict(os.environ, NB_PROF_OUT=SAMPLES)
    out_c = os.path.join(ROOT, "build", "prof_out.c")
    for _ in range(runs):
        subprocess.run([binary, input_path, "-I", INCLUDE_ROOT, "-o", out_c],
                       env=env, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
    count = sum(1 for line in open(SAMPLES) if not line.startswith("#"))
    return count


def peak_rss(binary, input_path):
    out_c = os.path.join(ROOT, "build", "prof_out.c")
    proc = subprocess.Popen([binary, input_path, "-I", INCLUDE_ROOT, "-o", out_c],
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    peak = 0
    while proc.poll() is None:
        try:
            with open("/proc/%d/status" % proc.pid, "r") as f:
                for line in f:
                    if line.startswith("VmHWM"):
                        peak = max(peak, int(line.split()[1]))
        except OSError:
            return None
        time.sleep(0.005)
    return peak / 1024.0 if peak else None


WIN_SRC = os.path.join(TOOLS, "prof_win.c")
TRACE_SRC = os.path.join(TOOLS, "prof_trace.c")
TRACE_OBJ = os.path.join(ROOT, "build", "prof_trace.o")

# 剖析 stage2 源码时可被 --source/--include 覆盖；默认仍为 stage1b。
INCLUDE_ROOT = os.path.join(ROOT, "stage1b")
SOURCE_PATH = os.path.join(ROOT, "stage1b", "nblc.mud")


def build_instrumented_trace(nblc, source, out_exe, cflags, release):
    """-finstrument-functions 版本（trace 模式）。"""
    build = os.path.join(ROOT, "build")
    run([CC] + cflags + ["-c", TRACE_SRC, "-o", TRACE_OBJ])
    objs = []
    for name in ("nbrt_core", "nbrt_data", "nbrt_ffi", "nbrt_io",
                 "nbrt_value", "nbrt_gc"):
        obj = os.path.join(build, "tr_" + name + ".o")
        run([CC] + cflags + ["-g", "-finstrument-functions", "-c",
                             os.path.join(ROOT, "runtime", name + ".c"),
                             "-o", obj])
        objs.append(obj)
    c_path = os.path.join(build, "prof_stage1_tr.c")
    argv = ([sys.executable, nblc] if nblc.endswith(".py") else [nblc])
    root = INCLUDE_ROOT if not nblc.endswith(".py") else os.path.join(ROOT, "stage0")
    run(argv + [source, "-I", root] + (["--release"] if release else [])
        + ["-o", c_path])
    # -g：mingw 的 COFF 符号表里没有 static 函数，只能靠 DWARF（addr2line）。
    run([CC] + cflags + ["-g", "-finstrument-functions", c_path, TRACE_OBJ]
        + objs + ["-lm", "-o", out_exe])
    return out_exe


def build_instrumented_win(nblc, source, out_exe, cflags, release):
    """winsample 模式：机器码保持 -O2，只多链一个 watch 线程。"""
    build = os.path.join(ROOT, "build")
    win_obj = os.path.join(build, "prof_win.o")
    run([CC] + cflags + ["-c", WIN_SRC, "-o", win_obj])
    objs = []
    for name in ("nbrt_core", "nbrt_data", "nbrt_ffi", "nbrt_io",
                 "nbrt_value", "nbrt_gc"):
        obj = os.path.join(build, name + ".o")
        src = os.path.join(ROOT, "runtime", name + ".c")
        if not os.path.isfile(obj) or os.path.getmtime(obj) < os.path.getmtime(src):
            run([CC] + cflags + ["-g", "-c", src, "-o", obj])
        objs.append(obj)
    c_path = os.path.join(build, "prof_stage1_win.c")
    argv = ([sys.executable, nblc] if nblc.endswith(".py") else [nblc])
    root = INCLUDE_ROOT if not nblc.endswith(".py") else os.path.join(ROOT, "stage0")
    run(argv + [source, "-I", root] + (["--release"] if release else [])
        + ["-o", c_path])
    run([CC] + cflags + ["-g", c_path, win_obj] + objs
        + ["-lm", "-lwinmm", "-lpsapi", "-o", out_exe])
    return out_exe


def addr2line(binary, addrs):
    """用 DWARF 把静态地址映射到函数名（mingw 的 COFF 里没有局部符号，
    只能走 addr2line；ELF 上同样可用）。addrs 去重后一次批量调用。"""
    unique = sorted(set(addrs))
    if not unique:
        return {}
    names = {}
    chunk = 200
    for base in range(0, len(unique), chunk):
        part = unique[base:base + chunk]
        argv = ["addr2line", "-f", "-C", "-e", binary] + ["0x%x" % a for a in part]
        try:
            text = run(argv).stdout.decode("utf-8", "replace")
        except SystemExit:
            return {}
        lines = text.splitlines()
        for index, addr in enumerate(part):
            name = lines[2 * index] if 2 * index < len(lines) else "??"
            if name in ("??", ""):
                continue
            names[addr] = name.split("(")[0].strip()
    return names


def win_profile(binary, input_path, runs, top):
    """跑 runs 轮 winsample，聚合样本并按函数排序。"""
    dump = os.path.join(ROOT, "build", "prof.win")
    out_c = os.path.join(ROOT, "build", "prof_out.c")
    env = dict(os.environ, NB_PROF_OUT=dump)
    raw = []
    delta = 0
    stack_base = stack_limit = stack_low = stack_reserved = 0
    rss = None
    for _ in range(runs):
        if os.path.isfile(dump):
            os.remove(dump)
        proc = subprocess.run([binary, input_path, "-I", INCLUDE_ROOT, "-o", out_c],
                              env=env, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL)
        if proc.returncode != 0 or not os.path.isfile(dump):
            sys.stderr.write("prof: winsample run failed (%d)\n" % proc.returncode)
            return [], 0, {}
        anchor = None
        anchor_name = None
        pcs = []
        for line in open(dump):
            parts = line.split()
            if len(parts) == 3 and parts[0] == "#anchor":
                anchor = int(parts[1], 16)
                anchor_name = parts[2]
                continue
            if len(parts) == 2 and parts[0] == "#base":
                continue
            if len(parts) == 5 and parts[0] == "#stack":
                stack_base = int(parts[1], 16)
                stack_limit = int(parts[2], 16)
                stack_low = int(parts[3], 16)
                stack_reserved = int(parts[4], 16)
                continue
            if len(parts) >= 3 and parts[0] == "#rss":
                rss = (int(parts[1]) / (1024.0 * 1024.0),
                       int(parts[2]) / (1024.0 * 1024.0),
                       int(parts[3]) / (1024.0 * 1024.0))
                continue
            if len(parts) >= 1 and parts[0]:
                pcs.append(int(parts[0], 16))
        if anchor and anchor_name:
            for start, _end, name in symbols(binary):
                if name == anchor_name:
                    delta = anchor - start
                    break
        raw.extend(addr - delta for addr in pcs)
    names = addr2line(binary, raw)
    counter = collections.Counter()
    total = 0
    for addr in raw:
        name = names.get(addr)
        if name is None or name.startswith("."):
            # addr2line 对落在数据/资源节里的采样点会给出节名（如 .rsrc），
            # 那些不是函数样本，不应计入分母。
            continue
        counter[name] += 1
        total += 1
    stats = {"stack_base": stack_base, "stack_limit": stack_limit,
             "stack_low": stack_low, "stack_reserved": stack_reserved,
             "rss": rss}
    return counter.most_common(top), total, stats


def trace_profile(binary, input_path, top):
    """跑一遍 trace 版本，把 (静态地址, 次数, 自用秒) 映射到函数名。"""
    out_c = os.path.join(ROOT, "build", "prof_out.c")
    dump = os.path.join(ROOT, "build", "prof.trace")
    if os.path.isfile(dump):
        os.remove(dump)
    env = dict(os.environ, NB_PROF_OUT=dump)
    proc = subprocess.run([binary, input_path, "-I", INCLUDE_ROOT, "-o", out_c],
                          env=env, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL)
    if proc.returncode != 0 or not os.path.isfile(dump):
        sys.stderr.write("prof: trace run failed (%d)\n" % proc.returncode)
        return [], 0.0
    raw = []
    anchor = None
    anchor_name = None
    for line in open(dump):
        parts = line.split()
        if len(parts) == 3 and parts[0] == "#anchor":
            anchor = int(parts[1], 16)
            anchor_name = parts[2]
            continue
        if len(parts) == 2 and parts[0] == "#base":
            continue
        if len(parts) != 3:
            continue
        raw.append((int(parts[0], 16), int(parts[1]), float(parts[2])))
    # 运行期地址 → 静态地址：用锚符号在 nm 里的地址算重定位偏移。
    delta = 0
    if anchor and anchor_name:
        for start, _end, name in symbols(binary):
            if name == anchor_name:
                delta = anchor - start
                break
    raw = [(addr - delta, calls, self_s) for addr, calls, self_s in raw]
    names = addr2line(binary, [addr for addr, _calls, _self in raw])
    merged = {}
    total = 0.0
    for addr, calls, self_s in raw:
        name = names.get(addr)
        if name is None:
            continue
        got_calls, got_self = merged.get(name, (0, 0.0))
        merged[name] = (got_calls + calls, got_self + self_s)
        total += self_s
    rows = sorted(((v[1], v[0], k) for k, v in merged.items()), reverse=True)
    return rows[:top], total


def symbols(binary):
    """nm -S 的 (start, end, name) 列表，按 start 排序。

    mingw 的 COFF 符号表对很多符号给 size 0，这时退化成"到下一个符号为止"；
    真正的函数名对齐（含 static 函数）走 addr2line + DWARF。
    """
    out = run(["nm", "-S", "-n", "--defined-only", binary]).stdout
    text = out.decode("utf-8", "replace")
    raw = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) >= 4:
            try:
                start = int(parts[0], 16)
                size = int(parts[1], 16)
            except ValueError:
                continue
            raw.append((start, size, parts[3]))
    raw.sort()
    table = []
    for index, (start, size, name) in enumerate(raw):
        if size:
            end = start + size
        elif index + 1 < len(raw):
            end = raw[index + 1][0]
        else:
            end = start + 4096
        table.append((start, max(end, start + 1), name))
    return table


def symbolize(binary):
    """posix 模式：把采样文件里的 PC 落回函数（nm 区间，ELF 上够用）。"""
    table = symbols(binary)
    if not table:
        sys.stderr.write("prof: no symbols in %s (stripped?)\n" % binary)
        return collections.Counter(), 0, 0
    starts = [entry[0] for entry in table]
    counter = collections.Counter()
    total = 0
    missed = 0
    base = None
    for line in open(SAMPLES):
        line = line.strip()
        if line.startswith("#base"):
            base = int(line.split()[1], 16)
            continue
        if not base:
            continue
        pc = int(line, 16) - base
        index = bisect.bisect_right(starts, pc) - 1
        if index >= 0 and table[index][1] > pc:
            counter[table[index][2]] += 1
            total += 1
        else:
            missed += 1
    return counter, total, missed


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/prof.py",
                                 description="采样剖析编译器自身（SIGPROF + nm）")
    ap.add_argument("--nblc", metavar="PATH",
                    help="用哪个编译器编 stage1（默认 build/old/nblc，没有就 "
                         "退回 stage0/nblc.py）。.py 不认识 --release，会退回 "
                         "debug 模式")
    ap.add_argument("--input", default=os.path.join(ROOT, "stage1b", "nblc.mud"),
                    help="剖析时编译哪份输入（默认 stage1 自编译）")
    ap.add_argument("--source", metavar="PATH",
                    help="用哪个源码构建被剖析的编译器（默认 stage1b/nblc.mud；"
                         "剖析 stage2 时用 stage2/nblc.mud）")
    ap.add_argument("--include", metavar="DIR",
                    help="编译源码与运行时输入的模块搜索根（默认跟随 --source 目录，"
                         "否则 stage1b）")
    ap.add_argument("--bin", metavar="PATH",
                    help="不重新构建，直接剖析这个（带 shim 的）可执行文件")
    ap.add_argument("--no-build", action="store_true",
                    help="复用 build/prof_stage1")
    ap.add_argument("--runs", type=int, default=6, help="跑几轮（默认 6）")
    ap.add_argument("--top", type=int, default=20, help="打印前 N 个函数")
    ap.add_argument("--rss", action="store_true", help="顺带量峰值 RSS")
    ap.add_argument("--cflags", default="-std=c99 -O2")
    ap.add_argument("--mode", choices=("auto", "posix", "winsample", "trace"),
                    default="auto",
                    help="profile 方式：posix = SIGPROF 采样；winsample = Windows "
                         "挂起主线程采样；trace = -finstrument-functions 计时"
                         "（跨平台但慢 3~5 倍）")
    ap.add_argument("--trace", dest="mode", action="store_const", const="trace",
                    help="等同 --mode trace")
    opts = ap.parse_args(argv)

    global INCLUDE_ROOT, SOURCE_PATH
    if opts.source:
        SOURCE_PATH = opts.source if os.path.isabs(opts.source) else os.path.join(ROOT, opts.source)
    if opts.include:
        INCLUDE_ROOT = opts.include if os.path.isabs(opts.include) else os.path.join(ROOT, opts.include)
    elif opts.source:
        INCLUDE_ROOT = os.path.dirname(SOURCE_PATH)
    if opts.source and not opts.input:
        pass

    mode = opts.mode
    if mode == "auto":
        mode = "winsample" if os.name == "nt" else "posix"

    cflags = opts.cflags.split()
    target = os.path.join(ROOT, "build", "prof_stage1"
                          + (".exe" if os.name == "nt" else ""))
    if opts.bin:
        target = os.path.abspath(opts.bin)
    elif not opts.no_build:
        nblc = opts.nblc
        if nblc is None:
            seed = os.path.join(ROOT, "build", "old", "nblc"
                                + (".exe" if os.name == "nt" else ""))
            nblc = seed if os.path.isfile(seed) else os.path.join(
                ROOT, "stage0", "nblc.py")
        nblc = nblc if os.path.isabs(nblc) else os.path.join(ROOT, nblc)
        release = not nblc.endswith(".py")
        print("prof: building instrumented stage1 with %s%s (%s mode)"
              % (os.path.basename(nblc), " (release)" if release else " (debug)",
                 mode))
        builder = {"trace": build_instrumented_trace,
                   "winsample": build_instrumented_win}.get(
                       mode, build_instrumented)
        builder(nblc, SOURCE_PATH, target, cflags, release)

    default_input = os.path.join(ROOT, "stage1b", "nblc.mud")
    in_opt = opts.input
    if opts.source and in_opt == default_input:
        in_opt = SOURCE_PATH
    input_path = in_opt if os.path.isabs(in_opt) else os.path.join(ROOT, in_opt)
    print("prof: %d runs on %s" % (opts.runs, os.path.relpath(input_path, ROOT)))
    if mode == "winsample":
        rows, total, stats = win_profile(target, input_path, opts.runs,
                                         opts.top)
        if not rows:
            return 1
        print("\n%d samples\n" % total)
        print("%8s %8s  %s" % ("self%", "samples", "function"))
        for name, hits in rows:
            print("%7.2f%% %8d  %s" % (100.0 * hits / total, hits, name))
        base = stats.get("stack_base") or 0
        limit = stats.get("stack_limit") or 0
        low = stats.get("stack_low") or 0
        reserved = stats.get("stack_reserved") or 0
        if base and low:
            print("\n栈：最深用了 %.1f KB / 保留 %.1f KB（%.1f%%；"
                  "已提交下界距底 %.1f KB）"
                  % ((base - low) / 1024.0, reserved / 1024.0,
                     100.0 * (base - low) / max(reserved, 1),
                     (base - limit) / 1024.0))
        mem = stats.get("rss")
        if mem is not None:
            print("内存：峰值 RSS %.0f MB（当前 %.0f MB，提交峰值 %.0f MB）"
                  % mem)
        return 0

    if mode == "trace":
        rows, total = trace_profile(target, input_path, opts.top)
        if not rows:
            return 1
        print("\n%8s %12s  %s" % ("self%", "calls", "function"))
        for self_s, calls, name in rows:
            pct = 100.0 * self_s / total if total else 0.0
            print("%7.2f%% %12d  %s" % (pct, calls, name))
        print("\n(trace 模式：慢 3~5 倍，只看占比；调用次数是准的)")
        if opts.rss:
            rss = peak_rss(target, input_path)
            if rss is not None:
                print("峰值 RSS: %.0f MB" % rss)
        return 0
    count = collect(target, input_path, opts.runs)
    counter, total, missed = symbolize(target)
    if not total:
        print("prof: 没有拿到样本（平台可能不支持 ITIMER_PROF + ucontext？）")
        return 1

    print("\n%d samples, %d symbolized, %d outside symbols\n" % (count, total, missed))
    print("%8s %8s  %s" % ("self%", "samples", "function"))
    for name, hits in counter.most_common(opts.top):
        print("%7.2f%% %8d  %s" % (100.0 * hits / total, hits, name))

    if opts.rss:
        rss = peak_rss(target, input_path)
        if rss is not None:
            print("\n峰值 RSS: %.0f MB" % rss)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
