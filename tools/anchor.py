# -*- coding: utf-8 -*-
"""tools/anchor.py - 自举锚点：把"当前这一版编译器"封存成可脱离一切重建的种子。

为什么需要它：`docs/bootstrap.md` 里的链子每一环都要求"上一版编译器能编下一版
源码"。这隐含了一个前提——**链子起点那一版必须永远能重建**。现在起点是
`stage0`（Python），于是：

  * 一旦 stage0 真的跑不动了（新机器、没有 Python、语义被新语法甩开），
    整条链就断了，因为 `stage1b/nblc.mud` 的最新版可能已经用了 stage0 不认识的
    语法。

封存一个 **种子**（seed）就解掉这个依赖：种子是"某一版 stage1 源码生成的 C"，
只要有一个 C 编译器就能编出那一版编译器，然后从它开始一路自举到今天。

    python tools/anchor.py seal      # 生成 vendor/genesis/{nblc.c.gz,MANIFEST}
    python tools/anchor.py build      # 解压 + cc → build/genesis/nblc
    python tools/anchor.py verify     # 重新生成一遍，比 hash（防悄悄漂移）
    python tools/anchor.py chain      # build + 用种子编当前 mainline + 验 fixpoint

`seal` 用**当前仓库的编译器**（默认 build/old/nblc，没有就退回 stage0）生成 C；
`verify` 会在临时目录重做一遍并比对 sha256——如果它变了，说明 stage1 源码或
runtime 的产物形状变了，属于"要显式重新封存"的决定，不能悄悄发生。
"""

import argparse
import gzip
import hashlib
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import split_c  # noqa: E402
VENDOR = os.path.join(ROOT, "vendor", "genesis")
SEED_GZ = os.path.join(VENDOR, "nblc.c.gz")
MANIFEST = os.path.join(VENDOR, "MANIFEST")
SOURCE = os.path.join(ROOT, "stage1b", "nblc.mud")
BUILD = os.path.join(ROOT, "build", "genesis")
RUNTIME = ("nbrt_core", "nbrt_data", "nbrt_ffi", "nbrt_io", "nbrt_value")

CC = os.environ.get("CC", "gcc")
CFLAGS = ["-std=c11", "-O2"]


def exe(stem):
    return stem + (".exe" if os.name == "nt" else "")


def run(argv, **kwargs):
    proc = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          **kwargs)
    if proc.returncode != 0:
        sys.stderr.write("anchor: command failed (%d): %s\n"
                         % (proc.returncode, " ".join(argv)))
        sys.stderr.write(proc.stderr.decode("utf-8", "replace")[-2000:])
        raise SystemExit(2)
    return proc


def default_compiler():
    seed = os.path.join(ROOT, "build", "old", exe("nblc"))
    if os.path.isfile(seed):
        return seed
    return os.path.join(ROOT, "stage0", "nblc.py")


def compiler_argv(path):
    return [sys.executable, path] if path.endswith(".py") else [path]


def generate_c(compiler, out_c):
    argv = compiler_argv(compiler)
    extra = [] if compiler.endswith(".py") else ["--release"]
    root = os.path.join(ROOT, "stage0" if compiler.endswith(".py") else "stage1b")
    run(argv + [SOURCE, "-I", root] + extra + ["-o", out_c])
    with open(out_c, "rb") as f:
        return f.read()


def build_runtime():
    os.makedirs(BUILD, exist_ok=True)
    srcs = [os.path.join(ROOT, "runtime", name + ".c") for name in RUNTIME]
    rc, err, objs = split_c.compile_objects(
        CC, CFLAGS, srcs, BUILD, jobs=split_c.default_jobs())
    if rc != 0:
        sys.stderr.write("anchor: runtime cc failed (%d): %s\n" % (rc, err))
        raise SystemExit(2)
    return objs


def link_exe(c_path, out_exe, objs):
    split_dir = c_path + ".split"
    rc, err = split_c.compile_single_c(
        CC, CFLAGS, c_path, objs + ["-lm"], [], out_exe,
        split_dir=split_dir, jobs=split_c.default_jobs())
    shutil.rmtree(split_dir, ignore_errors=True)
    if rc != 0:
        sys.stderr.write("anchor: cc failed (%d): %s\n%s\n"
                         % (rc, c_path, err[-2000:]))
        raise SystemExit(2)


def build_from_seed(out_exe):
    """只用 vendor/genesis 里的种子 + gcc 把编译器编出来。"""
    os.makedirs(BUILD, exist_ok=True)
    if not os.path.isfile(SEED_GZ):
        sys.stderr.write("anchor: no seed yet: %s\n" % SEED_GZ)
        return None
    c_text = gzip.decompress(open(SEED_GZ, "rb").read())
    c_path = os.path.join(BUILD, "seed.c")
    with open(c_path, "wb") as f:
        f.write(c_text)
    link_exe(c_path, out_exe, build_runtime())
    return out_exe


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def scratch(name):
    """临时文件目录：放在 build/ 下。

    不用 tempfile：这台 Windows 上原生进程写 %TEMP% 会 EACCES（Python 能写，
    CRT 的 _open 不能），换目录最省事，也方便出错后去捡现场。
    """
    os.makedirs(BUILD, exist_ok=True)
    return os.path.join(BUILD, name)


def cmd_seal(opts):
    compiler = opts.nblc or default_compiler()
    os.makedirs(VENDOR, exist_ok=True)
    c_text = generate_c(compiler, scratch("seal.c"))
    with gzip.GzipFile(SEED_GZ, "wb", compresslevel=9, mtime=0) as f:
        f.write(c_text)
    tag = run(["git", "describe", "--tags", "--always"]).stdout
    lines = [
        "# 自举种子（tools/anchor.py seal 生成，勿手改）",
        "compiler: %s" % os.path.basename(compiler),
        "source: stage1b/nblc.mud",
        "c_bytes: %d" % len(c_text),
        "c_sha256: %s" % hashlib.sha256(c_text).hexdigest(),
        "gz_bytes: %d" % os.path.getsize(SEED_GZ),
        "git: %s" % tag.decode("utf-8", "replace").strip(),
        "",
        "重建：python tools/anchor.py build   （只需要一个 C 编译器）",
    ]
    with open(MANIFEST, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print("anchor: sealed %s (C %d bytes -> gz %d bytes)"
          % (os.path.relpath(SEED_GZ, ROOT), len(c_text),
             os.path.getsize(SEED_GZ)))
    return 0


def cmd_build(opts):
    out_exe = os.path.join(BUILD, exe("nblc"))
    if build_from_seed(out_exe) is None:
        return 1
    print("anchor: built %s from seed" % os.path.relpath(out_exe, ROOT))
    return 0


def cmd_verify(opts):
    if not os.path.isfile(SEED_GZ):
        sys.stderr.write("anchor: no seed to verify\n")
        return 1
    recorded = ""
    if os.path.isfile(MANIFEST):
        for line in open(MANIFEST, encoding="utf-8"):
            if line.startswith("c_sha256:"):
                recorded = line.split(":", 1)[1].strip()
    compiler = opts.nblc or default_compiler()
    c_text = generate_c(compiler, scratch("verify.c"))
    got = hashlib.sha256(c_text).hexdigest()
    if got != recorded:
        sys.stderr.write("anchor: FAIL seed drifted\n"
                         "  recorded %s\n  now      %s\n"
                         "  如果这是有意改产物形状，重新 seal 并提交。\n"
                         % (recorded or "(none)", got))
        return 1
    print("anchor: OK seed matches (%s)" % got[:16])
    return 0


def cmd_chain(opts):
    """种子 → mainline → fixpoint。整条链不碰 stage0，也不碰 Python。

    种子是**旧版** codegen 的快照，所以它编出来的 C 与今天的 mainline 不同
    （只要还能编出可用的编译器就够——这正是种子的作用）。真正要验的是：
      * 种子能编当前仓库的 stage1 源码（否则说明源码用了种子不认识的东西，
        链子断了）；
      * 编出来的 mainline 再走一轮，C 逐字节相同（新 codegen 自己幂等）。
    """
    genesis = os.path.join(BUILD, exe("nblc"))
    if build_from_seed(genesis) is None:
        return 1
    print("anchor: seed compiler = %s" % os.path.relpath(genesis, ROOT))
    first = os.path.join(BUILD, "mainline.c")
    second = os.path.join(BUILD, "mainline2.c")
    third = os.path.join(BUILD, "mainline3.c")
    run([genesis, SOURCE, "-I", os.path.join(ROOT, "stage1b"), "--release", "-o", first])
    mainline = os.path.join(BUILD, exe("mainline"))
    objs = build_runtime()
    link_exe(first, mainline, objs)
    run([mainline, SOURCE, "-I", os.path.join(ROOT, "stage1b"), "--release", "-o", second])
    mainline2 = os.path.join(BUILD, exe("mainline2"))
    link_exe(second, mainline2, objs)
    run([mainline2, SOURCE, "-I", os.path.join(ROOT, "stage1b"), "--release", "-o", third])
    a = open(second, "rb").read()
    b = open(third, "rb").read()
    if a != b:
        sys.stderr.write("anchor: FAIL fixpoint（mainline -> mainline' 的 C 不同）\n")
        return 1
    print("anchor: chain OK（种子 -> mainline -> mainline'，mainline 这一级逐字节幂等）")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/anchor.py",
                                 description="自举锚点：封存/重建种子编译器")
    ap.add_argument("--nblc", metavar="PATH",
                    help="seal/verify 用哪个编译器（默认 build/old/nblc，"
                         "没有就退回 stage0/nblc.py）")
    sub = ap.add_subparsers(dest="command", required=True)
    for name in ("seal", "build", "verify", "chain"):
        sub.add_parser(name)
    opts = ap.parse_args(argv)
    return {"seal": cmd_seal, "build": cmd_build,
            "verify": cmd_verify, "chain": cmd_chain}[opts.command](opts)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
