#!/usr/bin/env python3
"""Unified nblang CLI driver: `nbl run` / `nbl build` / `nbl check`.

Usage:
  python3 tools/nbl.py check app.mud [-I dir]...
  python3 tools/nbl.py build app.mud [-o app.exe] [--release] [-I dir]...
  python3 tools/nbl.py run app.mud [--release] [-I dir]... [-- args...]
"""
from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STD_DIR = ROOT / "stage2"
RUNTIME_DIR = ROOT / "runtime"
RUNTIME_SRCS = [
    RUNTIME_DIR / "nbrt_core.c",
    RUNTIME_DIR / "nbrt_data.c",
    RUNTIME_DIR / "nbrt_ffi.c",
    RUNTIME_DIR / "nbrt_gc.c",
    RUNTIME_DIR / "nbrt_io.c",
    RUNTIME_DIR / "nbrt_value.c",
]


def find_nblc() -> Path:
    candidates = [
        ROOT / "stage2" / "bin" / "nblc1.exe",
        ROOT / "stage2" / "bin" / "nblc1",
        ROOT / "stage1b" / "bin" / "nblc.exe",
        ROOT / "stage1b" / "bin" / "nblc",
    ]
    for c in candidates:
        if c.exists():
            return c
    raise FileNotFoundError("no nblc compiler found; run `python3 bootstrap.py` first")


def find_cc() -> str:
    for name in ("gcc", "clang", "cc"):
        found = shutil.which(name)
        if found:
            return found
    raise FileNotFoundError("no C compiler (gcc/clang/cc) found in PATH")


def compile_to_bin(src: Path, out_bin: Path, include_dirs: list[str], release: bool) -> int:
    nblc = find_nblc()
    cc = find_cc()
    with tempfile.TemporaryDirectory(prefix="nbl_") as tmp:
        c_path = Path(tmp) / "out.c"
        cmd = [str(nblc), "-I", str(STD_DIR)]
        for inc in include_dirs:
            cmd.extend(["-I", inc])
        if release:
            cmd.append("--release")
        cmd.extend([str(src), "-o", str(c_path)])
        r = subprocess.run(cmd)
        if r.returncode != 0:
            return r.returncode

        cflags = ["-std=c99", "-O2" if release else "-O0", f"-I{RUNTIME_DIR}"]
        cc_cmd = [cc, *cflags, str(c_path), *(str(s) for s in RUNTIME_SRCS), "-o", str(out_bin)]
        if os.name != "nt":
            cc_cmd.append("-lm")
        r2 = subprocess.run(cc_cmd)
        return r2.returncode


def cmd_check(args: argparse.Namespace) -> int:
    nblc = find_nblc()
    cmd = [str(nblc), "-c", "-I", str(STD_DIR)]
    for inc in args.include:
        cmd.extend(["-I", inc])
    cmd.append(args.file)
    return subprocess.run(cmd).returncode


def cmd_build(args: argparse.Namespace) -> int:
    src = Path(args.file)
    if args.output:
        out_bin = Path(args.output)
    else:
        suffix = ".exe" if os.name == "nt" else ""
        out_bin = src.with_suffix(suffix)
    out_bin.parent.mkdir(parents=True, exist_ok=True)
    return compile_to_bin(src, out_bin, args.include, args.release)


def cmd_run(args: argparse.Namespace) -> int:
    src = Path(args.file)
    suffix = ".exe" if os.name == "nt" else ""
    with tempfile.TemporaryDirectory(prefix="nbl_run_") as tmp:
        out_bin = Path(tmp) / f"app{suffix}"
        rc = compile_to_bin(src, out_bin, args.include, args.release)
        if rc != 0:
            return rc
        prog_args = args.prog_args
        if prog_args and prog_args[0] == "--":
            prog_args = prog_args[1:]
        return subprocess.run([str(out_bin), *prog_args]).returncode


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="nbl", description="nblang one-click build/run/check driver")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_check = sub.add_parser("check", help="Type-check a .mud file")
    p_check.add_argument("file")
    p_check.add_argument("-I", dest="include", action="append", default=[])
    p_check.set_defaults(func=cmd_check)

    p_build = sub.add_parser("build", help="Compile a .mud file to an executable")
    p_build.add_argument("file")
    p_build.add_argument("-o", "--output", default=None)
    p_build.add_argument("--release", action="store_true")
    p_build.add_argument("-I", dest="include", action="append", default=[])
    p_build.set_defaults(func=cmd_build)

    p_run = sub.add_parser("run", help="Compile and run a .mud file, passing through exit code")
    p_run.add_argument("file")
    p_run.add_argument("--release", action="store_true")
    p_run.add_argument("-I", dest="include", action="append", default=[])
    p_run.add_argument("prog_args", nargs=argparse.REMAINDER)
    p_run.set_defaults(func=cmd_run)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
