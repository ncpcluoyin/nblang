# -*- coding: utf-8 -*-
"""util - 各模块共用的小工具与公共常量。

这里只放"没有依赖、谁都能用"的东西，避免模块之间互相 import 成环。
"""

# 编译器版本。随规范版本一起走：S0 冻结规范 v3.31，stage0 记为 0.3.0。
VERSION = "0.3.0"

# 语言 int 是 64 位有符号（spec/01-semantics.md §2、§7.1）。
INT_MIN = -(2 ** 63)
INT_MAX = 2 ** 63 - 1

# 8 种值的 tag（spec/01-semantics.md §2）。Python 侧只在调试输出里用，
# 真正的 tag 由 runtime/nbrt.c 的 C 代码定义，两边必须一致。
TAG_INT = 0
TAG_STR = 1
TAG_ARR = 2
TAG_REC = 3
TAG_FN = 4
TAG_NULL = 5
TAG_HANDLE = 6
TAG_FLOAT = 7


def plural(count, word):
    """拼出 "1 error" / "2 errors" 这样的词。"""
    return "%d %s%s" % (count, word, "" if count == 1 else "s")


def debug_float(value):
    """浮点的调试写法（04 §5.1）：`%.17g`，没有 '.' / 'e' / 'E' 时补 ".0"。

    只用于 -ast / -ir 快照（两者都靠人看与逐字节比对）。C 产物里的浮点
    字面量与 `string.to_string_float` 都是纯 `%.17g`，不补 ".0"——三处别混
    （04 §5.1 明文规定）。
    """
    text = "%.17g" % value
    if "." not in text and "e" not in text and "E" not in text:
        text += ".0"
    return text
