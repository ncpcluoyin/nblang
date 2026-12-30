# -*- coding: utf-8 -*-
"""run.py - nblang stage0 的回归测试运行器（spec v3.35）。

用法：

    python tests/run.py                # 跑全部
    python tests/run.py -k arith       # 只跑名字含 arith 的
    python tests/run.py --update       # 用当前结果重写期望文件

用例约定
--------

``tests/cases/NAME.mud`` —— 能编译运行的程序：

    NAME.in       喂给 stdin 的字节（可选）
    NAME.args     程序参数（shell 规则切分，可选）
    NAME.out      期望 stdout（缺省为空）
    NAME.err      期望 stderr（panic 用例）
    NAME.status   期望退出码（缺省 0）

``tests/compile_errors/NAME.mud`` —— 必须编译失败：只跑 nblc，比对 .err，期望退 1。

``tests/cli/NAME.mud`` —— -tokens / -ast / -deps 快照。

``tests/ir/NAME.mud`` —— -ir 快照（NAME.ir）。

``tests/golden/NAME.mud`` —— 生成的 C 全文快照（NAME.c）：锁 codegen 形状，
stage0 冻结后它是"产物形状"的唯一护栏。

``--nblc PATH`` 换掉被测编译器（默认冻结的 stage0），``--update`` 重写期望文件。

所有 nblc 调用都带 ``-I 仓库根目录``（std/ 在根目录下，模块名 std/core/io
解析成 std/core/io.mud），并以“源文件所在目录 + 文件名”调用：入口模块名
是文件名的清洗后 basename（04 §1），与 cwd 无关。每个用例的 C 与运行时
nbrt.o 一起链接。
"""

import argparse
import glob
import itertools
import os
import re
import shlex
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import split_c  # noqa: E402
STAGE0 = os.path.join(ROOT, "stage0")
NBLC = os.path.join(STAGE0, "nblc.py")
# 被测编译器：默认冻结的 stage0；--nblc 可以换成任意编译器（stage1 产物、
# 上一版 old nblc……）。测试套件因此能脱离 stage0 独立跑（docs/bootstrap.md）。
NBLC_CMD = None
# stage2 默认严格检查；legacy tests/run.py 用例沿用旧宽松语义，显式传 --loose。
NBLC_LOOSE = False
# 形状快照（-ir / golden）是否参与：只有显式 --nblc 指定"当前编译器"时才跑。
SHAPE_SNAPSHOTS = False
STD_DIR = os.path.join(STAGE0)
CASES = os.path.join(ROOT, "tests", "cases")
COMPILE_ERRORS = os.path.join(ROOT, "tests", "compile_errors")
CLI_CASES = os.path.join(ROOT, "tests", "cli")
IR_CASES = os.path.join(ROOT, "tests", "ir")
GOLDEN_CASES = os.path.join(ROOT, "tests", "golden")
BUILD = os.path.join(ROOT, "build", "tests")

CC = os.environ.get("CC", "gcc")
CFLAGS = ["-std=c99", "-O2", "-Wall", "-Wextra"]
JOBS = split_c.default_jobs()

# runtime 的物理划分（02 §3 v3.33）：多个 .c -> build/libnbrt.a。
RUNTIME_DIR = os.path.join(ROOT, "runtime")
NBRT_SRCS = sorted(glob.glob(os.path.join(RUNTIME_DIR, "nbrt_*.c")))
NBRT_H = os.path.join(ROOT, "runtime", "nbrt.h")
NBRT_LIB = os.path.join(BUILD, "libnbrt.a")
AR = os.environ.get("AR", "ar")


class Results:
    def __init__(self):
        self.passed = 0
        self.skipped = []
        self.failed = []

    def pass_case(self, name):
        self.passed += 1
        print("PASS %s" % name)

    def skip_case(self, name, reason):
        self.skipped.append((name, reason))
        print("SKIP %s: %s" % (name, reason))

    def fail_case(self, name, reason):
        self.failed.append((name, reason))
        print("FAIL %s: %s" % (name, reason))


def run_command(args, stdin=b"", cwd=ROOT):
    proc = subprocess.run(args, cwd=cwd, input=stdin,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return proc.returncode, proc.stdout, proc.stderr


def read_bytes(path, default=b""):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return default


def write_bytes(path, data):
    with open(path, "wb") as f:
        f.write(data)


def first_difference(expected, actual):
    if expected == actual:
        return None
    limit = min(len(expected), len(actual))
    for i in range(limit):
        if expected[i] != actual[i]:
            return ("first difference at byte %d: expected %r, got %r"
                    % (i, expected[i:i + 20], actual[i:i + 20]))
    if len(expected) < len(actual):
        return ("extra output: %r" % (actual[len(expected):len(expected) + 40],))
    return ("missing output: %r" % (expected[len(actual):len(actual) + 40],))


def check_bytes(results, name, label, expected, actual, path=None,
                update=False):
    if update and path is not None:
        write_bytes(path, actual)
        return True
    diff = first_difference(expected, actual)
    if diff is None:
        return True
    results.fail_case(name, "%s mismatch: %s" % (label, diff))
    return False


def build_runtime(results):
    """把 runtime/nbrt_*.c 并行编成 build/libnbrt.a（运行时库）。"""
    os.makedirs(BUILD, exist_ok=True)
    rc, err, objs = split_c.compile_objects(CC, CFLAGS, NBRT_SRCS, BUILD,
                                           jobs=JOBS)
    if rc != 0:
        results.fail_case("build/runtime",
                          "cc failed (%d): %s" % (rc, err.strip()))
        return False
    if os.path.isfile(NBRT_LIB):
        os.remove(NBRT_LIB)
    rc, _out, err = run_command([AR, "rcs", NBRT_LIB] + objs)
    if rc != 0:
        results.fail_case("build/runtime",
                          "ar failed (%d): %s"
                          % (rc, err.decode("utf-8", "replace").strip()))
        return False
    return True


def set_nblc(path):
    """选定被测编译器：.py 用当前解释器跑，其余当可执行文件直接跑。"""
    global NBLC_CMD, STD_DIR
    path = os.path.abspath(path)
    if path.endswith(".py"):
        NBLC_CMD = [sys.executable, path]
    else:
        NBLC_CMD = [path]
    p = path.replace("\\", "/")
    global NBLC_LOOSE
    NBLC_LOOSE = ("/stage2/" in p)
    STD_DIR = None
    for name in ("stage1b", "stage1a", "stage0"):
        if ("/" + name + "/") in p:
            STD_DIR = os.path.join(ROOT, name)
            break
    if STD_DIR is None:
        # build/mainline 等产物默认按新 stage1b 的 std 跑
        STD_DIR = os.path.join(ROOT, "stage1b")


def nblc_cmd(source, extra):
    """构造一次 nblc 调用（04 §1：入口模块名 = 清洗后的 basename）。

    用“源文件所在目录 + 文件名”调用，入口模块名就是文件名的清洗后
    basename；这样同一份用例的模块名与 cwd、仓库位置都无关。
    """
    program = NBLC_CMD if NBLC_CMD is not None else [sys.executable, NBLC]
    pre = ["--loose"] if NBLC_LOOSE else []
    return program + pre + [os.path.basename(source), "-I", STD_DIR] + extra


def run_nblc(source, extra):
    """跑一次 nblc：cwd 设成源文件所在目录（见 nblc_cmd）。"""
    return run_command(nblc_cmd(source, extra), cwd=os.path.dirname(source))


def compile_to_executable(source, name):
    c_path = os.path.join(BUILD, name + ".c")
    exe_path = os.path.join(BUILD, name)
    if os.name == "nt":
        exe_path += ".exe"
    rc, out, err = run_nblc(source, ["-o", c_path])
    if rc != 0:
        return None, "nblc failed (%d): %s" % (
            rc, err.decode("utf-8", "replace").strip())
    link_flags = []
    try:
        with open(c_path + ".libs", "r", encoding="utf-8") as f:
            link_flags = [line.strip() for line in f if line.strip()]
    except OSError:
        pass
    link_flags = [flag for flag in link_flags if flag != "-lnbrt"]
    if os.name == "nt":
        # 10-std-c §2：Windows 没有 -lm（数学符号在 CRT 里），链接时跳过。
        link_flags = [flag for flag in link_flags if flag != "-lm"]
    split_dir = os.path.join(BUILD, "split_" + name)
    rc, err = split_c.compile_single_c(
        CC, CFLAGS, c_path, [NBRT_LIB], link_flags, exe_path,
        split_dir=split_dir, jobs=JOBS)
    import shutil as _shutil
    _shutil.rmtree(split_dir, ignore_errors=True)
    if rc != 0:
        return None, "cc failed (%d): %s" % (rc, err.strip())
    return exe_path, None


def _run_runtime_case(source, name):
    base = os.path.join(CASES, name)
    exe, error = compile_to_executable(source, name)
    if error:
        return (name, base, None, None, None, error)
    args = []
    if os.path.isfile(base + ".args"):
        with open(base + ".args", "r", encoding="utf-8") as f:
            args = shlex.split(f.read())
    stdin = read_bytes(base + ".in")
    rc, out, err = run_command([exe] + args, stdin=stdin)
    return (name, base, rc, out, err, None)


def run_runtime_cases(results, pattern, update):
    sources = []
    for source in sorted(glob.glob(os.path.join(CASES, "*.mud"))):
        name = os.path.splitext(os.path.basename(source))[0]
        if pattern and pattern not in name:
            continue
        sources.append((source, name))
    import concurrent.futures
    jobs = min(JOBS, max(1, len(sources)))
    if jobs <= 1:
        outcomes = [_run_runtime_case(s, n) for s, n in sources]
    else:
        with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
            outcomes = list(ex.map(lambda p: _run_runtime_case(p[0], p[1]),
                                   sources))
    for name, base, rc, out, err, error in outcomes:
        if error:
            lowered = error.lower()
            if name.startswith("zlib") and ("zlib" in lowered
                                            or "-lz" in lowered):
                results.skip_case(name, "zlib not available")
                continue
            results.fail_case(name, error)
            continue

        expected_status = 0
        if os.path.isfile(base + ".status"):
            with open(base + ".status", "r", encoding="utf-8") as f:
                expected_status = int(f.read().strip())
        expected_out = read_bytes(base + ".out")
        expected_err = read_bytes(base + ".err")

        ok = True
        if update:
            write_bytes(base + ".out", out)
            if err:
                write_bytes(base + ".err", err)
            elif os.path.isfile(base + ".err"):
                os.remove(base + ".err")
            if rc != 0:
                write_bytes(base + ".status", ("%d\n" % rc).encode())
            elif os.path.isfile(base + ".status"):
                os.remove(base + ".status")
        else:
            if rc != expected_status:
                results.fail_case(name, "exit status %d, expected %d "
                                        "(stderr: %r)"
                                  % (rc, expected_status, err))
                ok = False
            ok = check_bytes(results, name, "stdout", expected_out, out,
                             base + ".out", update) and ok
            if expected_err or err:
                ok = check_bytes(results, name, "stderr", expected_err, err,
                                 base + ".err", update) and ok
        if ok:
            results.pass_case(name)


def run_compile_error_cases(results, pattern, update):
    for source in sorted(glob.glob(os.path.join(COMPILE_ERRORS, "*.mud"))):
        name = os.path.splitext(os.path.basename(source))[0]
        if pattern and pattern not in name:
            continue
        base = os.path.join(COMPILE_ERRORS, name)
        rc, out, err = run_nblc(source, [])
        if update:
            write_bytes(base + ".err", err)
            results.pass_case(name)
            continue
        expected_err = read_bytes(base + ".err")
        ok = True
        if rc != 1:
            results.fail_case(name, "exit status %d, expected 1 (stderr: %r)"
                              % (rc, err))
            ok = False
        ok = check_bytes(results, name, "stderr", expected_err, err,
                         base + ".err", update) and ok
        if ok:
            results.pass_case(name)


def run_cli_cases(results, pattern, update):
    for source in sorted(glob.glob(os.path.join(CLI_CASES, "*.mud"))):
        name = os.path.splitext(os.path.basename(source))[0]
        if pattern and pattern not in name:
            continue
        base = os.path.join(CLI_CASES, name)
        # -deps 也进快照：v3.30 定死了「一行一模块、按初始化顺序、模块名」的格式。
        for flag, suffix in (("-tokens", ".tokens"), ("-ast", ".ast"),
                             ("-deps", ".deps")):
            expected_path = base + suffix
            rc, out, err = run_nblc(source, [flag])
            if update:
                write_bytes(expected_path, out)
                results.pass_case("%s%s" % (name, suffix))
                continue
            if rc != 0:
                results.fail_case(name + suffix,
                                  "%s failed (%d): %r" % (flag, rc, err))
                continue
            expected = read_bytes(expected_path)
            if check_bytes(results, name + suffix, flag, expected, out,
                           expected_path, update):
                results.pass_case(name + suffix)


def shape_snapshots_apply():
    """形状快照（-ir / golden）只对"当前编译器"有意义。

    stage0 冻结在 v3.36-genesis，产物形状不再演进；拿它跑 -ir/golden 只会
    报"和今天的形状不一样"，那是预期的差异，不是回归。行为测试（运行期 /
    编译错误 / CLI）仍然对 stage0 全跑，它是最好的语义参考。
    """
    return SHAPE_SNAPSHOTS


def run_golden_cases(results, pattern, update):
    """codegen 形状快照：整份生成的 C 逐字节比对（tests/golden/*.c）。

    stage0 冻结（v3.36-genesis）之后，`compare.py` 再也拿不到"stage0 的产物"
    当参考，所以"产物形状"这一层要单独锁住：静态名字表、栈/arena 作用域的
    选法、字面量、字段下标缓存、FFI glue、顶层布局……凡是 emit_c / lower 的
    排版或决策变化，都会在这里变成一条可 review 的 diff。

    重新生成：`python tests/run.py --update -k golden`
    用某个编译器生成：`python tests/run.py --nblc build/old/nblc --update -k golden`
    """
    if not shape_snapshots_apply():
        results.skip_case("golden", "冻结的 stage0 不参与形状快照（用 --nblc 跑）")
        return
    for source in sorted(glob.glob(os.path.join(GOLDEN_CASES, "*.mud"))):
        name = os.path.splitext(os.path.basename(source))[0]
        if pattern and pattern not in name:
            continue
        expected_path = os.path.join(GOLDEN_CASES, name + ".c")
        rc, out, err = run_nblc(source, [])
        if update:
            if rc != 0:
                results.fail_case("golden/" + name,
                                  "nblc failed (%d): %r" % (rc, err))
                continue
            write_bytes(expected_path, out)
            results.pass_case("golden/" + name)
            continue
        if rc != 0:
            results.fail_case("golden/" + name,
                              "nblc failed (%d): %r" % (rc, err))
            continue
        expected = read_bytes(expected_path)
        if check_bytes(results, "golden/" + name, "generated C", expected, out,
                       expected_path, update):
            results.pass_case("golden/" + name)


def run_ir_cases(results, pattern, update):
    if not shape_snapshots_apply():
        results.skip_case("ir", "冻结的 stage0 不参与形状快照（用 --nblc 跑）")
        return
    for source in sorted(glob.glob(os.path.join(IR_CASES, "*.mud"))):
        name = os.path.splitext(os.path.basename(source))[0]
        if pattern and pattern not in name:
            continue
        base = os.path.join(IR_CASES, name)
        rc, out, err = run_nblc(source, ["-ir"])
        expected_path = base + ".ir"
        if update:
            write_bytes(expected_path, out)
            results.pass_case(name + ".ir")
            continue
        if rc != 0:
            results.fail_case(name + ".ir", "-ir failed (%d): %r" % (rc, err))
            continue
        expected = read_bytes(expected_path)
        if check_bytes(results, name + ".ir", "-ir", expected, out,
                       expected_path, update):
            results.pass_case(name + ".ir")


def read_text(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def check_contract(results):
    """静态检查：runtime 声明/实现/标准库绑定三者一致。

    runtime 是仓库里的真 C 文件：runtime/nbrt.h（声明，会原样嵌进生成的
    C）与 runtime/nbrt_*.c（实现，编成 libnbrt.a）。这里直接读文件，不经
    stage0 的 Python 包装，避免"两份真相"。
    """
    header = read_text(NBRT_H)
    impl = "".join(read_text(src) for src in NBRT_SRCS)

    # nbrt.h 会被原样嵌进生成的 C，09 §8 要求产物里没有注释。
    if "/*" in header or "//" in header:
        results.fail_case("static/runtime_contract",
                          "runtime/nbrt.h must not contain comments "
                          "(it is embedded verbatim into generated C)")
        return

    declared = set(re.findall(r"\b(nb_[a-z_0-9]+)\s*\(", header))
    # v3.33（02 §3 / 09 §8）：热路径函数可以在 nbrt.h 里写成 static inline
    # 定义。那类函数没有 nbrt.o 里的外部符号，但仍然是"有实现"的。
    # 两种写法：`static inline NBX_UNUSED`（普通内联）与 `NBX_LEAF`（强制内联，
    # 见 09 §8）。两者都是"有实现"。
    inline_defined = set(re.findall(
        r"static\s+inline\b[^{;]*?\b(nb_[a-z_0-9]+)\s*\(", header))
    inline_defined |= set(re.findall(
        r"NBX_LEAF\s+[A-Za-z_][A-Za-z_0-9 *]*?\b(nb_[a-z_0-9]+)\s*\(", header))
    implemented = set(re.findall(r"\b(nb_[a-z_0-9]+)\s*\(", impl))
    implemented |= inline_defined
    missing = sorted(declared - implemented)
    if missing:
        results.fail_case("static/runtime_contract",
                          "declared but not implemented: %s"
                          % ", ".join(missing))
        return

    missing = []
    std_files = []
    for stage_name in ("stage0", "stage1a", "stage1b"):
        std_files += glob.glob(os.path.join(ROOT, stage_name, "std", "**", "*.mud"),
                               recursive=True)
    if not std_files:
        std_files = glob.glob(os.path.join(ROOT, "std", "**", "*.mud"),
                              recursive=True)
    for source in std_files:
        text = read_text(source)
        for symbol in re.findall(r'c_bind_(?:func|value)\("([^"]+)"', text):
            if symbol.startswith("nb_") and symbol not in declared:
                missing.append("%s (%s)" % (symbol,
                                            os.path.relpath(source, ROOT)))
    if missing:
        results.fail_case("static/runtime_contract",
                          "not declared in runtime/nbrt.h: %s"
                          % ", ".join(missing))
        return
    results.pass_case("static/runtime_contract")


def check_panic_text(results):
    """01 §9.5：消息里的名字一律是语言层的，不能出现 nb_ 前缀。

    扫所有用例的 .err（panic 文本与编译错误文本），出现 nb_ 就算违规——
    那是 runtime 私有符号，用户从没见过。两处例外：std/c 的 <who> 是 C 符号
    （不是 nb_*）；record 的 field / set_field / has_field 明文保留 str 角色，
    消息里允许这三个 nb_ 名字（01 §9.5 / 02 §3）。
    """
    allowed = ("nb_field", "nb_set_field", "nb_has_field")
    bad = []
    for directory in (CASES, COMPILE_ERRORS):
        for path in glob.glob(os.path.join(directory, "*.err")):
            text = read_bytes(path).decode("utf-8", "replace")
            for name in allowed:
                text = text.replace(name, "")
            if "nb_" in text:
                bad.append(os.path.basename(path))
    if bad:
        results.fail_case("static/panic_text",
                          "runtime symbol leaked into messages: %s"
                          % ", ".join(sorted(bad)))
        return
    results.pass_case("static/panic_text")


def check_names(results):
    """04 §1 / 09 §3 / 08 §1：入口名清洗、`<mangled>` 单射、模块名段首规则。

    这三条是 v3.30 定死的产物契约：入口名必须是清洗过的 basename（绝对路径
    进不了产物），`<mangled>` 必须单射（`a/b` 与 `a__b` 不能撞全局），模块名
    每个段的首字符必须是字母或 `_`（否则 nb_mod_123 编不过）。
    """
    if STAGE0 not in sys.path:
        sys.path.insert(0, STAGE0)
    import modules
    import lower

    bad = []
    entry_cases = (
        ("dir/main.mud", "main"),
        ("D:/x/foo-bar.mud", "foo_bar"),
        ("./2pass.mud", "_2pass"),
        ("---.mud", "___"),
        ("", "entry"),
    )
    for path, want in entry_cases:
        got = modules.entry_module_name(path)
        if got != want:
            bad.append("entry_module_name(%r) = %r, want %r"
                       % (path, got, want))

    mangle_cases = (
        ("std/core/array", "std_S_core_S_array"),
        ("a_b", "a_U_b"),
        ("a/b", "a_S_b"),
        ("a__b", "a_U__U_b"),
        ("main", "main"),
    )
    for name, want in mangle_cases:
        got = lower.mangle(name)
        if got != want:
            bad.append("mangle(%r) = %r, want %r" % (name, got, want))
    # 单射性：`_U_`/`_S_` 是三字符 token，'_' 只作为 token 的首字符出现，
    # 所以这套编码是**前缀码**（任意两个 token 互不为前缀），唯一可解码 ⇒
    # 单射。这里用穷举把长度 ≤ 4 的样本全查一遍，防止有人改规则时改坏。
    alphabet = ("a", "_", "/", "U", "S", "0")
    samples = []
    for length in range(1, 5):
        samples.extend("".join(chars)
                       for chars in itertools.product(alphabet,
                                                      repeat=length))
    seen = {}
    for name in samples:
        encoded = lower.mangle(name)
        other = seen.setdefault(encoded, name)
        if other != name:
            bad.append("mangle collision: %r and %r -> %r"
                       % (other, name, encoded))
            break

    for name in ("123", "a/1b", "", "a//b", "a/"):
        if not modules._invalid_module_name(name):
            bad.append("module name %r should be rejected (08 §1)" % name)

    # 08 §1（v3.32）：判重键是字符串——入口键 = 命令行参数原样，模块键 =
    # 搜索目录原样 + "/" + 模块名 + ".mud"，不做 abspath / normcase。
    key_cases = (
        ("", "io", "io.mud"),
        (".", "io", "./io.mud"),
        ("lib", "a/b", "lib/a/b.mud"),
        ("tests/cases", "prelude", "tests/cases/prelude.mud"),
    )
    for directory, name, want in key_cases:
        got = modules._module_key(directory, name)
        if got != want:
            bad.append("module_key(%r, %r) = %r, want %r"
                       % (directory, name, got, want))

    # 08 §1（v3.32）：入口名与 import 名相同、但指向不同文件 →
    # `duplicate module name`（不是链接期重复符号）。fixture 现场生成：
    #   sub/main.mud 是入口（模块名 main），-I other 里也有 main.mud。
    fixture = os.path.join(BUILD, "dupname")
    subdir = os.path.join(fixture, "sub")
    otherdir = os.path.join(fixture, "other")
    os.makedirs(subdir, exist_ok=True)
    os.makedirs(otherdir, exist_ok=True)
    with open(os.path.join(subdir, "main.mud"), "w",
              encoding="utf-8", newline="\n") as f:
        f.write('let d = import("main");\n'
                'let main = lmb () { d };\n'
                'export main;\n')
    with open(os.path.join(otherdir, "main.mud"), "w",
              encoding="utf-8", newline="\n") as f:
        f.write("let v = 1;\nexport v;\n")
    rc, _out, err = run_command(
        (NBLC_CMD if NBLC_CMD is not None else [sys.executable, NBLC])
        + ["sub/main.mud", "-I", "other"],
        cwd=fixture)
    text = err.decode("utf-8", "replace")
    if rc != 1 or "duplicate module name: main" not in text:
        bad.append("duplicate module name not reported (rc=%d, stderr=%r)"
                   % (rc, text))

    if bad:
        results.fail_case("static/names", "; ".join(bad))
        return
    results.pass_case("static/names")


def check_determinism(results):
    """09 §10：同一份源码两次产出的 C 逐字节相同，且没有版本/时间/绝对路径。"""
    source = os.path.join(ROOT, "tests", "cli", "imports.mud")
    if not os.path.isfile(source):
        results.fail_case("static/deterministic", "sample source missing")
        return
    first = os.path.join(BUILD, "det1.c")
    second = os.path.join(BUILD, "det2.c")
    os.makedirs(BUILD, exist_ok=True)
    for output in (first, second):
        rc, out, err = run_nblc(source, ["-o", output])
        if rc != 0:
            results.fail_case("static/deterministic",
                              "nblc failed: %r" % err)
            return
    data1 = read_bytes(first)
    data2 = read_bytes(second)
    if data1 != data2:
        results.fail_case("static/deterministic",
                          "two compilations differ")
        return
    text = data1.decode("utf-8", "replace")
    for bad in (ROOT, "0.3.0", "nblc", "/*", "\r\n"):
        if bad and bad in text:
            results.fail_case("static/deterministic",
                              "generated C contains %r" % bad)
            return
    # 09 §6：位置只经 nb_set_here 写，生成代码不直接碰 nb_here 的字段。
    if "nb_here." in text or "nb_set_here(" not in text:
        results.fail_case("static/deterministic",
                          "generated C must use nb_set_here, not nb_here fields")
        return
    # 09 §10 第 8 条：产物加 -Wall 编译无 warning。
    rc, out, err = run_command([CC] + CFLAGS + ["-Werror", "-c", first,
                                                "-o",
                                                os.path.join(BUILD, "det.o")])
    if rc != 0:
        results.fail_case("static/deterministic",
                          "generated C not -Wall clean: %r"
                          % err.decode("utf-8", "replace")[:500])
        return
    results.pass_case("static/deterministic")


def check_sidecars(results):
    """04 §8 / 07 §1：`.libs` 的格式，以及写 stdout 时不生成 `.libs`。

    `.libs` 每行一个 `-l<名字>`、顺序按 09 §8（runtime 的 `nbrt` 在最前），
    以 `\\n` 结尾。`-o` 缺省（产物写 stdout）时不生成 `.libs`，只在 stderr
    打一条 note 列出第三方库（不含 `nbrt`，构建脚本总会单独链它）。
    """
    source = os.path.join(CASES, "math.mud")
    if not os.path.isfile(source):
        results.fail_case("static/sidecars", "sample source missing")
        return
    out = os.path.join(BUILD, "sidecar.c")
    rc, stdout, err = run_nblc(source, ["-o", out])
    if rc != 0:
        results.fail_case("static/sidecars", "nblc failed: %r" % err)
        return
    libs = read_bytes(out + ".libs")
    if libs != b"-lnbrt\n-lm\n":
        results.fail_case("static/sidecars",
                          "unexpected .libs: %r" % libs)
        return
    # -o 缺省：只写 stdout，不写 .libs；stderr 提示第三方库。
    rc, stdout, err = run_nblc(source, [])
    if rc != 0:
        results.fail_case("static/sidecars",
                          "stdout mode failed: %r" % err)
        return
    note = err.decode("utf-8", "replace")
    if "-lm" not in note or "nbrt" in note:
        results.fail_case("static/sidecars",
                          "stdout mode note wrong: %r" % note)
        return
    results.pass_case("static/sidecars")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tests/run.py")
    ap.add_argument("-k", "--filter", metavar="SUBSTR")
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--nblc", metavar="PATH",
                    help="测试哪个编译器（默认 stage0/nblc.py；可以给 "
                         "build/old/nblc 这样的 stage1 产物）")
    opts = ap.parse_args(argv)
    set_nblc(opts.nblc or NBLC)
    global SHAPE_SNAPSHOTS
    SHAPE_SNAPSHOTS = opts.nblc is not None
    os.makedirs(BUILD, exist_ok=True)

    results = Results()
    check_contract(results)
    check_panic_text(results)
    check_names(results)
    if build_runtime(results):
        check_determinism(results)
        check_sidecars(results)
        run_runtime_cases(results, opts.filter, opts.update)
        run_compile_error_cases(results, opts.filter, opts.update)
        run_cli_cases(results, opts.filter, opts.update)
        run_ir_cases(results, opts.filter, opts.update)
        run_golden_cases(results, opts.filter, opts.update)

    print()
    if results.failed:
        print("%d passed, %d skipped, %d failed"
              % (results.passed, len(results.skipped), len(results.failed)))
        for name, reason in results.failed:
            print("  FAIL %s: %s" % (name, reason))
        for name, reason in results.skipped:
            print("  SKIP %s: %s" % (name, reason))
        return 1
    print("%d passed, %d skipped, 0 failed"
          % (results.passed, len(results.skipped)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
