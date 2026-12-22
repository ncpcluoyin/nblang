# -*- coding: utf-8 -*-
"""tests/perf.py - 字符串构造路径的性能护栏（spec 02 §3.3.1，v3.35）。

**单独跑，不进 `tests/run.py` 的默认流程**：阈值放宽到只抓"数量级退化"，
但机器负载总会让绝对耗时抖，默认回归测试不该因此变红。

用法：
    python tests/perf.py                  # 字符串三项 + 自举时长
    python tests/perf.py --skip-bootstrap # 只跑字符串三项
    python tests/perf.py --repeats 5      # 每次测量多跑几轮取最短

判定分两档（防 flaky）：目标 `target` 内是 PASS；超过 target 但仍在回归线
`alarm` 内算 PASS（打印 note）；超过 alarm 算 FAIL（数量级退化）。

覆盖清单（v3.36 重新标定；v3.36 的帧优化把这三项与自举都拉快了 ~2x）：
    24  10 万次 to_string(12345)        target 0.15 s  alarm 0.5 s
    25  10 万次 format("{}: {}", [1,2]) target 0.25 s  alarm 0.8 s
    26  join 10 万段（每段 10 字节）    target 0.1 s   alarm 0.5 s（防 O(n^2)）
    27  bootstrap 自举（stage1 -> stage1，--release）target 0.7 s  alarm 1.4 s

阈值哲学没变：target 是"正常机器"的实测值附近，alarm 只抓数量级退化。
v3.36 实测（aarch64/Android/clang 21）：to_string 0.036 s、format 0.065 s、
join 0.001 s、自举 0.47 s——留了 2~3 倍余量给更慢的机器。
"""

import argparse
import os
import re
import subprocess
import sys

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
sys.path.insert(0, TESTS)

import run as runner  # noqa: E402  （复用 runtime 构建 / nblc 调用 / 链接）

PERF_SRC = os.path.join(TESTS, "perf", "strings.mud")

# (键, 说明, target 秒, alarm 秒)
STRING_CHECKS = [
    ("to_string_us", "to_string(int) x 100k", 0.15, 0.5),
    ("format_us", 'format("{}: {}", [1,2]) x 100k', 0.25, 0.8),
    ("join_us", "join(100k 段 x 10 字节)", 0.1, 0.5),
]


def parse_kv(text):
    values = {}
    for key, value in re.findall(r"([a-z_]+)=(\d+)", text):
        values[key] = int(value)
    return values


def build_perf_program(results):
    """编译 tests/perf/strings.mud 并把可执行文件路径返回。"""
    if not runner.build_runtime(results):
        return None
    exe, error = runner.compile_to_executable(PERF_SRC, "perf_strings")
    if error:
        results.fail_case("perf/strings", error)
        return None
    return exe


def measure_strings(results, exe, repeats):
    """跑 repeats 次，每个键取最短（最稳定的一侧）。"""
    best = {}
    env = os.environ.copy()
    env.setdefault("NB_GC", "0")  # benchmark escape for default-on GC
    for _ in range(repeats):
        proc = subprocess.run([exe], cwd=TESTS, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        rc, out, err = proc.returncode, proc.stdout, proc.stderr
        if rc != 0:
            results.fail_case("perf/strings",
                              "perf program failed (%d): %r"
                              % (rc, err.decode("utf-8", "replace").strip()))
            return None
        for key, value in parse_kv(out.decode("utf-8", "replace")).items():
            if key not in best or value < best[key]:
                best[key] = value
    return best


def report(results, name, got_us, target_s, alarm_s, unit="s"):
    """三档判定：target 内 PASS，alarm 内 PASS+note，alarm 外 FAIL。"""
    got_s = got_us / 1000000.0
    if got_s <= target_s:
        print("  PASS %-34s %6.3f s  (target %.3f s)" % (name, got_s, target_s))
        results.passed += 1
    elif got_s <= alarm_s:
        print("  PASS %-34s %6.3f s  (over target %.3f s, under alarm %.3f s)"
              % (name, got_s, target_s, alarm_s))
        results.passed += 1
    else:
        print("  FAIL %-34s %6.3f s  (alarm %.3f s)"
              % (name, got_s, alarm_s))
        results.failed.append((name, "%.3f s > alarm %.3f s"
                               % (got_s, alarm_s)))


def check_bootstrap(results, repeats):
    """跑 bootstrap.py 的 bench（--bench-repeats 1），取自举版编译 stage1 的耗时。"""
    print("\nbootstrap: 自举版编译 stage1（占位符 27，target 0.7 s / alarm 1.4 s）")
    script = os.path.join(ROOT, "bootstrap.py")
    env = os.environ.copy()
    env.setdefault("NB_GC", "0")  # benchmark escape for default-on GC
    proc = subprocess.run([sys.executable, script, "--bench-repeats",
                           str(repeats)], cwd=ROOT,
                          env=env,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    text = proc.stdout.decode("utf-8", "replace")
    if proc.returncode != 0:
        results.fail_case("perf/bootstrap",
                          "bootstrap.py failed (%d): %s"
                          % (proc.returncode,
                             proc.stderr.decode("utf-8", "replace").strip()[-400:]))
        return
    match = re.search(r"final 自举版, --release\s*:\s*([0-9.]+)\s*s", text)
    if match is None:
        results.fail_case("perf/bootstrap",
                          "bootstrap.py bench output has no release timing")
        return
    got_s = float(match.group(1))
    report(results, "bootstrap 自举版 --release", int(got_s * 1e6), 0.7, 1.4)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tests/perf.py")
    ap.add_argument("--repeats", type=int, default=3, metavar="N",
                    help="字符串性能的重复次数（默认 3，取最短）")
    ap.add_argument("--bench-repeats", type=int, default=1, metavar="N",
                    help="bootstrap.py 性能对比的重复次数（默认 1，省时）")
    ap.add_argument("--skip-bootstrap", action="store_true",
                    help="跳过自举时长检查")
    opts = ap.parse_args(argv)

    results = runner.Results()
    exe = build_perf_program(results)
    if exe is not None:
        print("perf: 字符串构造路径（best of %d）" % opts.repeats)
        values = measure_strings(results, exe, opts.repeats)
        if values is not None:
            for key, label, target_s, alarm_s in STRING_CHECKS:
                if key not in values:
                    results.fail_case("perf/" + key, "perf 程序没输出 " + key)
                    continue
                report(results, label, values[key], target_s, alarm_s)

    if not opts.skip_bootstrap:
        check_bootstrap(results, opts.bench_repeats)

    print()
    if results.failed:
        print("%d passed, %d failed" % (results.passed, len(results.failed)))
        for name, reason in results.failed:
            print("  FAIL %s: %s" % (name, reason))
        return 1
    print("%d passed, 0 failed" % results.passed)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))