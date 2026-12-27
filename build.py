# -*- coding: utf-8 -*-
"""build.py - 把 .mud 编译成可执行文件的一站式脚本。

分工（spec/04-interfaces.md §3、05-bootstrap.md §4）：

    nblc      只把 .mud 变成 C 源码，绝不调用外部程序；
    build.py   负责两件事：
               1. 把 runtime/nbrt_*.c 编成 build/libnbrt.a（运行时库，02 §3 v3.33）；
               2. 调 cc 把生成的 C 与 nbrt.o 链接成可执行文件。

nblc 与 runtime 是两个编译单元：nblc 在编译期只读 runtime/nbrt.h（公共
声明，原样嵌进生成的 C，09 §8）；runtime/nbrt_*.c 由本脚本单独编成
                静态库。

用法示例：

    python build.py examples/hello.mud              # 默认 stage2 编译器，生成 build/hello(.exe)
    python build.py examples/hello.mud --nblc stage1b/bin/nblc   # 指定旧编译器
    python build.py examples/fib.mud -o build/fib   # 指定产物路径
    python build.py examples/wc.mud --run -- README.md
    python build.py examples/hello.mud --keep-c     # 保留生成的 C 源码

退出码：0 成功；1 nblc 或 cc 失败；其余为 --run 时被运行程序的退出码。
"""

import argparse
import glob
import os
import shlex
import shutil
import subprocess
import sys

# 仓库根目录（本文件所在目录）与默认编译器位置。
ROOT = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import split_c  # noqa: E402
STAGE0 = os.path.join(ROOT, "stage0")
DEFAULT_STAGE = "stage2"
DEFAULT_NBLC_CANDIDATES = (
    os.path.join(ROOT, DEFAULT_STAGE, "bin",
                 "nblc1.exe" if os.name == "nt" else "nblc1"),
    os.path.join(ROOT, DEFAULT_STAGE, "bin",
                 "nblc.exe" if os.name == "nt" else "nblc"),
    os.path.join(ROOT, "build", "bootstrap",
                 "nblc.exe" if os.name == "nt" else "nblc"),
)
NBLC = next((p for p in DEFAULT_NBLC_CANDIDATES if os.path.isfile(p)),
            DEFAULT_NBLC_CANDIDATES[0])
BUILD_DIR = os.path.join(ROOT, "build")

def stage_root_for(compiler_path):
    """按编译器路径选对应 stage 的自带 std 根。"""
    p = os.path.abspath(compiler_path).replace("\\", "/")
    for name in ("stage2", "stage1b", "stage1a", "stage0"):
        if ("/" + name + "/") in p:
            return os.path.join(ROOT, name)
    return os.path.join(ROOT, DEFAULT_STAGE)

STD_DIR = stage_root_for(NBLC)
# runtime 的物理划分（02 §3 v3.33）：多个 .c 编译成 build/libnbrt.a，
# 链接时只拉真正用到的成员。编译器只按符号名引用，划分不影响产物。
RUNTIME_DIR = os.path.join(ROOT, "runtime")
NBRT_SRCS = sorted(glob.glob(os.path.join(RUNTIME_DIR, "nbrt_*.c")))
NBRT_LIB = os.path.join(BUILD_DIR, "libnbrt.a")
AR = os.environ.get("AR", "ar")


def build_arg_parser():
    """定义 build.py 的命令行。"""
    ap = argparse.ArgumentParser(
        prog="build.py",
        description="Compile a .mud file: nblc -> C, then cc -> executable. "
                    "nblc itself never calls cc; this script does.")
    ap.add_argument("source", metavar="file.mud",
                    help="the nblang source file to compile")
    ap.add_argument("-o", "--output", metavar="PATH",
                    help="write the executable to PATH "
                         "(default: build/<source stem>)")
    ap.add_argument("--nblc", metavar="PATH", default=NBLC,
                    help="compiler to use (default: stage2/bin/nblc1, fallback build/bootstrap/nblc). "
                         "Pass stage0/nblc.py for legacy stage0 compilation")
    ap.add_argument("--cc", default=os.environ.get("CC", "gcc"),
                    help="C compiler to use (default: $CC or gcc)")
    ap.add_argument("--cflags", default="-std=c11 -O2",
                    help="extra flags for cc (default: -std=c11 -O2)")
    ap.add_argument("--keep-c", action="store_true",
                    help="keep the generated C file next to the executable")
    ap.add_argument("-V", "--verbose", action="store_true",
                    help="pass -V to nblc: print scan/parse/lower/emit "
                         "debug messages to stderr")
    ap.add_argument("--release", action="store_true",
                    help="pass --release to nblc: omit panic location "
                         "instrumentation (09 §6.1)")
    ap.add_argument("--emit-only", action="store_true",
                    help="only generate C source, do not compile")
    ap.add_argument("--run", action="store_true",
                    help="run the executable after building it; arguments "
                         "after the options are passed to the program")
    ap.add_argument("-j", "--jobs", type=int, default=split_c.default_jobs(),
                    help="parallel gcc jobs for split C compile")
    ap.add_argument("--static-lib", action="store_true",
                    help="emit a static library archive instead of an executable")
    return ap


def default_output(source):
    """默认产物路径：build/<源文件名去扩展名>，Windows 上加 .exe。"""
    stem = os.path.splitext(os.path.basename(source))[0]
    path = os.path.join(BUILD_DIR, stem)
    if os.name == "nt":
        path += ".exe"
    return path


def default_lib_output(source):
    stem = os.path.splitext(os.path.basename(source))[0]
    return os.path.join(BUILD_DIR, "lib" + stem + ".a")


def run_command(cmd):
    """运行一个子进程并把它的输出原样透传到当前终端。"""
    try:
        return subprocess.call(cmd)
    except FileNotFoundError:
        sys.stderr.write("build.py: cannot find %r\n" % (cmd[0],))
        return 1


def _runtime_stamp(cc, cflags):
    """runtime 的"内容指纹"：源文件字节 + 编译器 + 编译参数。

    每次 build.py 都重编 6 个 runtime 单元要 ~0.7 s，而它们在一份仓库里
    99% 的时间是不变的。指纹相同且 libnbrt.a 还在就跳过（改 runtime 或改
    cflags 会自动失效，不需要 --clean）。
    """
    import hashlib
    digest = hashlib.sha256()
    digest.update(cc.encode("utf-8", "replace"))
    digest.update(b"\0")
    digest.update(cflags.encode("utf-8", "replace"))
    for src in NBRT_SRCS:
        digest.update(b"\0")
        digest.update(os.path.basename(src).encode("utf-8"))
        with open(src, "rb") as f:
            digest.update(f.read())
    return digest.hexdigest()


def build_runtime(cc, cflags, jobs=1):
    """把 runtime/nbrt_*.c 编成 build/libnbrt.a；返回 0 或失败码。

    带内容指纹缓存：指纹命中且库文件在就不重编（09 §10 只要求产物确定，
    不要求每次重编；库本身与编译参数一一对应）。
    """
    os.makedirs(BUILD_DIR, exist_ok=True)
    stamp_path = os.path.join(BUILD_DIR, "libnbrt.stamp")
    stamp = _runtime_stamp(cc, cflags)
    try:
        with open(stamp_path, "r", encoding="utf-8") as f:
            cached = f.read().strip()
    except OSError:
        cached = None
    if cached == stamp and os.path.isfile(NBRT_LIB):
        return 0

    rc, err, objs = split_c.compile_objects(
        cc, shlex.split(cflags), NBRT_SRCS, BUILD_DIR, jobs=jobs)
    if rc != 0:
        if err:
            sys.stderr.write(err)
        return rc
    if os.path.isfile(NBRT_LIB):
        os.remove(NBRT_LIB)
    rc = run_command([AR, "rcs", NBRT_LIB] + objs)
    if rc == 0:
        try:
            with open(stamp_path, "w", encoding="utf-8") as f:
                f.write(stamp + "\n")
        except OSError:
            pass
    return rc


def main(argv=None):
    if argv is None:
        argv = sys.argv[1:]
    # parse_known_args：--run 之后多出来的位置参数留给被运行的程序用。
    opts, program_args = build_arg_parser().parse_known_args(argv)
    program_args = [arg for arg in program_args if arg != "--"]
    if program_args and not opts.run:
        sys.stderr.write("build.py: unexpected arguments: %s "
                         "(they are only used with --run)\n"
                         % " ".join(program_args))
        return 1

    source = opts.source
    if not os.path.isfile(source):
        sys.stderr.write("build.py: no such file: %s\n" % source)
        return 1
    if not source.endswith(".mud"):
        sys.stderr.write("build.py: %s: unknown file suffix "
                         "(expected .mud)\n" % source)
        return 1

    output = opts.output or (default_lib_output(source) if opts.static_lib else default_output(source))
    c_path = os.path.splitext(output)[0] + ".c"

    try:
        os.makedirs(os.path.dirname(os.path.abspath(c_path)), exist_ok=True)
    except OSError as exc:
        sys.stderr.write("build.py: cannot create output directory: %s\n"
                         % (exc.strerror or exc))
        return 1

    # 1. nblc：.mud -> .c（只产文本，不碰 cc）。-I 仓库根目录 => 找到 std/。
    nblc = opts.nblc
    # 显式传 --nblc 的 stage1a/stage0 路径时保持兼容；默认走 stage2。
    if nblc.endswith(".py"):
        nblc_cmd = [sys.executable, nblc]
    else:
        nblc_cmd = [nblc]
    if opts.release and nblc.endswith(".py"):
        # stage0 Python 编译器冻结在 v3.36，不支持 --release。
        sys.stderr.write(
            "build.py: --release needs a compiler that supports it; stage0 "
            "is frozen without it. Build stage1 first and pass it with "
            "--nblc build/stage1-nblc.exe\n")
        return 1
    std_dir = stage_root_for(nblc)
    nblc_cmd += [source, "-I", std_dir, "-o", c_path]
    if opts.static_lib:
        nblc_cmd.append("--lib")
    if opts.verbose:
        nblc_cmd.append("-V")
    if opts.release:
        nblc_cmd.append("--release")
    rc = run_command(nblc_cmd)
    if rc != 0:
        return rc if rc else 1

    if opts.emit_only:
        sys.stderr.write("build.py: wrote %s\n" % c_path)
        return 0

    if opts.static_lib:
        objdir = c_path + ".objs"
        rc, err, objs = split_c.compile_objects(
            opts.cc, shlex.split(opts.cflags), NBRT_SRCS + [c_path],
            objdir, jobs=opts.jobs)
        if rc != 0:
            if err:
                sys.stderr.write(err)
            return rc
        if os.path.isfile(output):
            os.remove(output)
        rc = run_command([AR, "rcs", output] + objs)
        shutil.rmtree(objdir, ignore_errors=True)
        if rc != 0:
            return rc
        if not opts.keep_c:
            for path in (c_path, c_path + ".libs"):
                try:
                    os.remove(path)
                except OSError:
                    pass
        sys.stderr.write("build.py: wrote %s (header %s)\n"
                         % (output, os.path.splitext(output)[0] + ".h"))
        return 0

    # 2. 运行时库（nbrt）：每次构建都重编，保证与 runtime/nbrt_*.c 同步。
    rc = build_runtime(opts.cc, opts.cflags, jobs=opts.jobs)
    if rc != 0:
        return 1

    # 3. 外部 c_link 库：nblc 写在 <输出>.libs 里；nbrt 由本脚本直接链接。
    link_flags = []
    libs_path = c_path + ".libs"
    try:
        with open(libs_path, "r", encoding="utf-8") as f:
            link_flags = [line.strip() for line in f if line.strip()]
    except OSError:
        pass
    link_flags = [flag for flag in link_flags if flag != "-lnbrt"]
    if os.name == "nt":
        # 10-std-c §2：Windows 没有 -lm（数学符号在 CRT 里），构建脚本跳过它。
        link_flags = [flag for flag in link_flags if flag != "-lm"]

    split_dir = c_path + ".split"
    rc, err = split_c.compile_single_c(
        opts.cc, shlex.split(opts.cflags), c_path, [NBRT_LIB], link_flags,
        output, split_dir=split_dir, jobs=opts.jobs)
    shutil.rmtree(split_dir, ignore_errors=True)
    if rc != 0:
        if err:
            sys.stderr.write(err)
        return 1

    if not opts.keep_c:
        for path in (c_path, libs_path):
            try:
                os.remove(path)
            except OSError:
                pass

    sys.stderr.write("build.py: wrote %s\n" % output)

    if opts.run:
        return run_command([output] + program_args)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))