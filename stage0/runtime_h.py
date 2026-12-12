# -*- coding: utf-8 -*-
"""runtime_h - 定位并读取 runtime/nbrt.h（runtime 的公共声明）。

runtime 的源码**在仓库的 runtime/ 目录里**，是真正的 C 文件，不是 Python
字符串：

    runtime/nbrt.h   公共接口：类型、extern 全局、全部 ``nb_*`` 原型。
                     它会被**原样嵌进生成的 C**（spec/09-lowering.md §3、
                     §8：先 ``#include``，再 runtime 原型），所以那份文件
                     里不写注释、留版本号 —— 否则这些噪音会进产物。
    runtime/nbrt.c   实现。由 build.py / tests/run.py 编成 build/nbrt.o，
                     与生成的 C 分开编译后链接。

本模块只做两件事：找到 nbrt.h、把文本按"标准头 / runtime 原型"切成两段，
交给 emit_c。**不复制任何 C 文本**——唯一真相在 runtime/nbrt.h 里。

找不到文件属于编译器自身不完整（04 §6：内部不变量被打破），按 panic 处理：
往 stderr 写一行后退出码 2，而不是抛 Python traceback。
"""

import os
import sys

# 仓库根 = stage0/ 的父目录；runtime/ 随编译器一起走。
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NBRT_H = os.path.join(ROOT, "runtime", "nbrt.h")

# 读一次就缓存：一次编译里生成的所有模块共用同一段声明文本。
_cache = None


def _fail(message):
    """内部错误：按 04 §6 退 2，不抛 traceback。"""
    sys.stderr.write("nblc: internal error: %s\n" % message)
    raise SystemExit(2)


def _split(text):
    """把 nbrt.h 切成 (标准头, 声明)：开头连续的 ``#include`` 行是标准头。

    生成 C 的顺序是 ``#include``（标准头 + c_header）→ runtime 原型，
    所以标准头要单独拎出来，好让 c_header 的 include 排在原型的 include
    之后（09 §8 的顶层声明顺序）。两段都保留行尾换行，与旧实现一致。
    """
    lines = text.split("\n")
    i = 0
    while i < len(lines) and lines[i].startswith("#include "):
        i += 1
    if i == 0:
        _fail("%s: expected leading #include lines" % NBRT_H)
    includes = "\n".join(lines[:i]) + "\n"
    decls = "\n".join(lines[i:])
    if not decls.strip():
        _fail("%s: no declarations after #include lines" % NBRT_H)
    return includes, decls


def _load():
    """读 nbrt.h 并切成 (标准头, 声明)；结果缓存。"""
    global _cache
    if _cache is None:
        try:
            with open(NBRT_H, "r", encoding="utf-8") as f:
                text = f.read()
        except OSError as exc:
            _fail("cannot read runtime header %s: %s"
                  % (NBRT_H, exc.strerror or exc))
        _cache = _split(text)
    return _cache


def includes():
    """标准头文本（``#include <stdint.h>`` 那几行，带行尾换行）。"""
    return _load()[0]


def decls():
    """runtime 原型文本（嵌进生成的 C 的那段，带行尾换行）。"""
    return _load()[1]