# -*- coding: utf-8 -*-
"""tools/bench.py - 自编译耗时对比（交错测量，压掉机器漂移）。

为什么不是"跑一次比一次"：这台机器上同一份代码的耗时在几分钟内能漂 15~20%
（频率/后台负载），单次对比会把噪声当成收益。这里让两个被测对象**交替**跑
N 轮，报 min 与 median —— min 更抗噪，median 反映典型情况，两个都看。

    python tools/bench.py                       # stage0 vs build/mainline/nblc
    python tools/bench.py --reps 20
    python tools/bench.py --against build/old/nblc
    python tools/bench.py --reps 3 --guardrail 25   # 自编译 <= 基线 25%
"""

import argparse
import os
import statistics
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "stage1b", "nblc.mud")


def exe(path):
    if os.name == "nt" and not path.endswith(".exe") and os.path.isfile(path + ".exe"):
        return path + ".exe"
    return path


def argv_for(path, out_c, release):
    """(命令行, 标签)。

    默认比"默认模式产物"：stage0 没有 --release（它的产物永远带位置插桩），
    所以拿 stage1 的 --release 去比 CPython 是不公平的——那等于让 stage1
    少做一截工作。`--release` 只在两个 stage1 之间比才有意义。
    """
    path = exe(path)
    if path.endswith(".py"):
        return [sys.executable, path, SOURCE, "-I", os.path.join(ROOT, "stage0"), "-o", out_c], "stage0"
    extra = ["--release"] if release else []
    return ([path, SOURCE, "-I", os.path.join(ROOT, "stage1b")] + extra + ["-o", out_c],
            os.path.basename(path) + (" --release" if release else ""))


def one(argv):
    t = time.perf_counter()
    env = os.environ.copy()
    env.setdefault("NB_GC", "0")  # benchmark escape: GC 默认开启不影响编译器基线
    proc = subprocess.run(argv, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, env=env)
    return time.perf_counter() - t, proc.returncode


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/bench.py")
    ap.add_argument("--reps", type=int, default=10)
    ap.add_argument("--against", default=os.path.join("build", "mainline", "nblc"),
                    help="被改进的编译器（默认 build/mainline/nblc）")
    ap.add_argument("--baseline", default=os.path.join("stage0", "nblc.py"),
                    help="基线（默认冻结的 stage0，即 CPython）")
    ap.add_argument("--release", action="store_true",
                    help="stage1 侧用 --release（只与另一个 stage1 比时才有意义）")
    ap.add_argument("--guardrail", type=float, default=None,
                    metavar="PCT",
                    help="fail if min or median exceeds PCT%% of baseline")
    opts = ap.parse_args(argv)

    targets = [argv_for(os.path.join(ROOT, opts.baseline),
                        os.path.join(ROOT, "build", "bench_base.c"), opts.release),
               argv_for(os.path.join(ROOT, opts.against),
                        os.path.join(ROOT, "build", "bench_new.c"), opts.release)]
    times = {label: [] for _argv, label in targets}
    for i in range(opts.reps):
        order = targets if i % 2 == 0 else targets[::-1]
        for argv, label in order:
            dt, rc = one(argv)
            if rc != 0:
                sys.stderr.write("bench: %s 失败（exit %d）\n" % (label, rc))
                return 2
            times[label].append(dt)

    print("%-14s %8s %8s %8s" % ("compiler", "min", "median", "mean"))
    rows = []
    for _argv, label in targets:
        v = times[label]
        rows.append((label, min(v), statistics.median(v),
                     sum(v) / len(v)))
        print("%-14s %7.3fs %7.3fs %7.3fs" % rows[-1])
    base, new = rows[0], rows[1]
    pcts = []
    for idx, name in ((1, "min"), (2, "median")):
        pct = 100.0 * new[idx] / base[idx]
        pcts.append(pct)
        print("%s: %s 是基线的 %.0f%%（%.3fs vs %.3fs）"
              % (name, new[0], pct, new[idx], base[idx]))
    if opts.guardrail is not None:
        if max(pcts) > opts.guardrail:
            print("guardrail: FAIL (max %.0f%% > %.0f%%)" % (max(pcts), opts.guardrail))
            return 1
        print("guardrail: PASS (max %.0f%% <= %.0f%%)" % (max(pcts), opts.guardrail))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
