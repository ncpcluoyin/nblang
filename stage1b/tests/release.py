# -*- coding: utf-8 -*-
"""release.py - v3.33 `--release` 模式的验收脚本（spec/09-lowering.md §6.1）。

`--release` 只做一件事：**不生成 panic 位置插桩**（每条语句前的
`nb_set_here`）。所以它可以被三条不依赖 stage0 的性质完全钉死：

1. **C 文本关系**：release 的 C == debug 的 C 去掉所有
   `    nb_set_here(<f>, <l>, <c>);` 行；`-ir` 同理去掉 `  here <f> <l> <c>` 行。
   （不同模式的产物不可比——这里比的是"同一份源码两种模式的差"，不是与
   stage0 的差分。）
2. **行为**：同一用例 debug / release 两个可执行文件的退出码与 stdout 相同；
   panic 用例的 stderr 满足 `panic: <mod>:<l>:<c>: <msg>`（debug）→
   `panic: <msg>`（release），消息主体不变。
3. **自举**（`--full`）：A --release 生成 c1 → 用 c1 编出 A_rel →
   A_rel --release 复现 c1；且 A_rel 默认模式的产物 == stage0 的默认产物
   （编译器自身用哪种模式构建，不影响它生成什么）。

用法：

    python stage1/tests/release.py              # 全部性质（不含自举）
    python stage1/tests/release.py --full       # 额外的 release 自举检查
    python stage1/tests/release.py --bin PATH   # 用已有的 stage1 可执行文件
    python stage1/tests/release.py -k panic     # 只跑名字含 panic 的用例

退出码：0 通过；1 有差异；2 构建失败。
"""

import argparse
import glob
import os
import re
import shlex
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BUILD = os.path.join(ROOT, "build", "release-check")
STAGE1_ENTRY = os.path.join(ROOT, "stage1", "nblc.mud")
LIB = os.path.join(ROOT, "build", "libnbrt.a")

CC = os.environ.get("CC", "gcc")
CFLAGS = ["-std=c11", "-O2", "-Wall", "-Wextra"]

HERE_C = re.compile(r"^    nb_set_here\(\d+, \d+, \d+\);$")
HERE_IR = re.compile(r"^  here \d+ \d+ \d+$")
PANIC_LOC = re.compile(r"^panic: [^:\n]+:\d+:\d+: ")

# 文本层对比的语料：能编过的都算（panic 用例也在这里，它们的 C 同样可比）。
TEXT_DIRS = ("tests/cases", "tests/cli", "tests/ir", "examples")


class Results:
    def __init__(self):
        self.passed = 0
        self.skipped = []
        self.failed = []

    def ok(self, name):
        self.passed += 1

    def skip(self, name, why):
        self.skipped.append((name, why))

    def bad(self, name, why):
        self.failed.append((name, why))


def run(argv, cwd=ROOT, stdin=b""):
    return subprocess.run(argv, cwd=cwd, input=stdin,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def build_stage1(bin_path):
    if bin_path:
        return os.path.abspath(bin_path), None
    exe = os.path.join(ROOT, "build", "stage1-nblc.exe")
    proc = run([sys.executable, os.path.join(ROOT, "build.py"),
                STAGE1_ENTRY, "-o", exe])
    if proc.returncode != 0:
        return None, proc.stderr.decode("utf-8", "replace")[:600]
    return exe, None


def compile_c(exe, source, out_c, release):
    extra = ["--release"] if release else []
    return run([exe, os.path.basename(source), "-I", ROOT] + extra
               + ["-o", out_c], cwd=os.path.dirname(source))


def compile_ir(exe, source, release):
    extra = ["--release"] if release else []
    return run([exe, os.path.basename(source), "-I", ROOT] + extra + ["-ir"],
               cwd=os.path.dirname(source))


def link(c_path, exe_path):
    return run([CC] + CFLAGS + [c_path, LIB, "-o", exe_path])


def text_checks(results, exe, source, tag):
    """性质 1：release 的 C / IR == debug 去掉插桩行。"""
    c_debug = os.path.join(BUILD, tag + ".debug.c")
    c_release = os.path.join(BUILD, tag + ".release.c")
    a = compile_c(exe, source, c_debug, False)
    b = compile_c(exe, source, c_release, True)
    if a.returncode != 0 or b.returncode != 0:
        results.skip(tag, "compile failed (rc %d/%d)"
                     % (a.returncode, b.returncode))
        return False
    debug = open(c_debug, "r", encoding="utf-8").read()
    release = open(c_release, "r", encoding="utf-8").read()
    stripped = "\n".join(line for line in debug.split("\n")
                         if not HERE_C.match(line))
    if stripped != release:
        results.bad(tag, "release C != debug C minus nb_set_here lines")
        return False
    removed = len(debug.split("\n")) - len(stripped.split("\n"))

    ir_debug = compile_ir(exe, source, False)
    ir_release = compile_ir(exe, source, True)
    if ir_debug.returncode != 0 or ir_release.returncode != 0:
        results.bad(tag, "-ir failed in one mode")
        return False
    stripped_ir = "\n".join(line for line in ir_debug.stdout.decode().split("\n")
                            if not HERE_IR.match(line))
    if stripped_ir != ir_release.stdout.decode():
        results.bad(tag, "release -ir != debug -ir minus here lines")
        return False
    if removed == 0:
        results.bad(tag, "no nb_set_here lines found in debug C")
        return False
    return True


def behavior_checks(results, exe, source, tag):
    """性质 2：debug / release 可执行文件的 rc + stdout 相同；panic 文本降级。"""
    c_debug = os.path.join(BUILD, tag + ".debug.c")
    c_release = os.path.join(BUILD, tag + ".release.c")
    if not (os.path.isfile(c_debug) and os.path.isfile(c_release)):
        return
    exe_debug = os.path.join(BUILD, tag + ".debug.exe")
    exe_release = os.path.join(BUILD, tag + ".release.exe")
    if link(c_debug, exe_debug).returncode != 0:
        results.skip(tag, "debug link failed")
        return
    if link(c_release, exe_release).returncode != 0:
        results.bad(tag, "release link failed")
        return

    base = os.path.splitext(source)[0]
    stdin = b""
    if os.path.isfile(base + ".in"):
        stdin = open(base + ".in", "rb").read()
    args = []
    if os.path.isfile(base + ".args"):
        args = shlex.split(open(base + ".args", "r", encoding="utf-8").read())

    rd = run([exe_debug] + args, stdin=stdin)
    rr = run([exe_release] + args, stdin=stdin)
    if (rd.returncode, rd.stdout) != (rr.returncode, rr.stdout):
        results.bad(tag, "debug/release behavior differs (rc %d/%d)"
                    % (rd.returncode, rr.returncode))
        return
    if rd.returncode == 2:
        # panic：release 的 stderr 应等于 debug 去掉 "<mod>:<l>:<c>: "。
        want = PANIC_LOC.sub("panic: ", rd.stderr.decode("utf-8", "replace"))
        if want != rr.stderr.decode("utf-8", "replace"):
            results.bad(tag, "release panic text mismatch: %r vs %r"
                        % (rr.stderr, want.encode()))
            return
    elif rd.stderr != rr.stderr:
        results.bad(tag, "stderr differs without panic")
        return
    results.ok(tag)


def self_host_checks(results, exe):
    """性质 3：release 自举 + 模式无关性（--full）。"""
    print()
    print("== release 自举 ==")
    c1 = os.path.join(BUILD, "self_rel_a.c")
    a = compile_c(exe, STAGE1_ENTRY, c1, True)
    if a.returncode != 0:
        results.bad("self/release-c1", "A --release failed")
        return
    exe_rel = os.path.join(BUILD, "self_rel_a.exe")
    if link(c1, exe_rel).returncode != 0:
        results.bad("self/release-A", "link A_rel failed")
        return
    c2 = os.path.join(BUILD, "self_rel_b.c")
    b = compile_c(exe_rel, STAGE1_ENTRY, c2, True)
    if b.returncode != 0:
        results.bad("self/release-c2", "A_rel --release failed")
        return
    first = open(c1, "rb").read()
    second = open(c2, "rb").read()
    if first != second:
        results.bad("self/release-fixpoint",
                    "c1 %d bytes != c2 %d bytes" % (len(first), len(second)))
    else:
        print("PASS release-fixpoint：%d 字节逐字节相同" % len(first))
        results.ok("self/release-fixpoint")

    # 模式无关性：release 版编译器默认模式的产物 == stage0 默认产物
    c3 = os.path.join(BUILD, "self_default_by_rel.c")
    c = compile_c(exe_rel, STAGE1_ENTRY, c3, False)
    c0 = os.path.join(BUILD, "self_default_by_stage0.c")
    d = run([sys.executable, os.path.join(ROOT, "stage0", "nblc.py"),
             STAGE1_ENTRY, "-I", ROOT, "-o", c0])
    if c.returncode != 0 or d.returncode != 0:
        results.bad("self/mode-independence", "compile failed")
        return
    if open(c3, "rb").read() != open(c0, "rb").read():
        results.bad("self/mode-independence", "default C differs from stage0")
    else:
        print("PASS mode-independence：release 版编译器的默认产物 == stage0")
        results.ok("self/mode-independence")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="stage1/tests/release.py",
                                 description="--release 模式验收（09 §6.1）")
    ap.add_argument("--bin", metavar="PATH",
                    help="用已有的 stage1 可执行文件（默认重新构建）")
    ap.add_argument("-k", "--filter", metavar="SUBSTR",
                    help="只跑路径含 SUBSTR 的用例")
    ap.add_argument("--full", action="store_true",
                    help="额外做 release 自举与模式无关性检查")
    opts = ap.parse_args(argv)

    os.makedirs(BUILD, exist_ok=True)
    exe, err = build_stage1(opts.bin)
    if exe is None:
        sys.stderr.write("release.py: 构建 stage1 失败: %s\n" % err)
        return 2
    if not os.path.isfile(LIB):
        sys.stderr.write("release.py: 缺少 %s，先跑一次 build.py\n" % LIB)
        return 2

    corpus = []
    for rel in TEXT_DIRS:
        corpus.extend(glob.glob(os.path.join(ROOT, rel, "**", "*.mud"),
                                recursive=True))
    corpus = sorted(set(corpus))
    if opts.filter:
        corpus = [p for p in corpus if opts.filter in p.replace("\\", "/")]
    if not corpus:
        sys.stderr.write("release.py: 没有匹配的用例\n")
        return 1

    results = Results()
    runnable = ("tests/cases")
    print("== 文本与行为（debug vs release）==")
    for i, source in enumerate(corpus):
        rel = os.path.relpath(source, ROOT).replace("\\", "/")
        tag = "%03d_%s" % (i, os.path.splitext(os.path.basename(source))[0])
        if text_checks(results, exe, source, tag):
            if rel.startswith(tuple(runnable)):
                behavior_checks(results, exe, source, tag)
            else:
                results.ok(tag)

    if opts.full:
        self_host_checks(results, exe)

    print()
    if results.failed:
        print("%d passed, %d skipped, %d failed"
              % (results.passed, len(results.skipped), len(results.failed)))
        for name, why in results.failed:
            print("  FAIL %s: %s" % (name, why))
    else:
        print("%d passed, %d skipped, 0 failed"
              % (results.passed, len(results.skipped)))
    # 跳过也要可见：它们是"编不过的用例"（如无 main 的 cli 片段），
    # 不能默默少测一批。
    for name, why in results.skipped:
        print("  SKIP %s: %s" % (name, why))
    return 1 if results.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))