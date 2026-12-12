# -*- coding: utf-8 -*-
"""编译器消息输出模块：错误/警告/提示的着色打印，以及 -V 调试输出。

用法示例：
    messages.error("unexpected token '}'", ("a.nb", 3, 7))
    messages.warning("unused variable 'x'", ("a.nb", 12))
    messages.note("declared here", ("a.nb", 5))
    messages.debug("parsed %r" % (opts,))     # 只有开了 -V 才会真正打印

打印效果（第一个是定位信息，第二个是消息本身）：
    a.nb:3:7: error: unexpected token '}'
    a.nb:12: warning: unused variable 'x'
    a.nb:5: note: declared here
    nblc.py: debug: parsed Options(...)

所有消息默认写到 stderr；只有 stderr 是终端时才带上 ANSI 颜色，
这样重定向到文件或管道时不会出现乱码。
"""

import os
import sys

# 程序名，显示在“没有位置信息”的消息前面，例如 "nblc.py: error: ..."。
# 真正的名字由 nblc.py 调用 set_prog() 设置，这里只是默认值。
PROG = "nblc"

# ANSI 转义码表。名字 -> 字符串，颜色一律加粗（1;3x）方便在终端里看清。
# 用法见下面的 paint()。
_CODES = {
    "reset": "\033[0m",
    "bold": "\033[1m",
    "red": "\033[1;31m",
    "yellow": "\033[1;33m",
    "green": "\033[1;32m",
    "cyan": "\033[1;36m",
    "blue": "\033[1;34m",
    "magenta": "\033[1;35m",
}

# 每种消息级别用哪种颜色。_emit() 里按级别查这张表。
_LEVELS = {
    "error": "red",
    "warning": "yellow",
    "note": "cyan",
    "debug": "blue",
}

# 模块级状态（相当于全局开关）：
#   _color    None = 自动判断（stderr 是终端才着色）
#             True / False = 强制开 / 强制关（测试时很有用）
#   _debug    -V 打开后为 True，控制 debug() 是否输出
#   _errors / _warnings  计数器，编译结束后可以用来决定退出码
_color = None
_debug = False
_errors = 0
_warnings = 0


def set_prog(name):
    """设置消息前缀里的程序名，例如 "nblc.py"。"""
    global PROG
    PROG = name


def set_debug(flag):
    """打开/关闭调试消息（对应命令行 -V）。"""
    global _debug
    _debug = bool(flag)


def debugging():
    """调试消息是否开启，供其他模块决定要不要拼装昂贵的调试字符串。"""
    return _debug


def set_color(mode):
    """mode: None = 自动判断，True = 强制着色，False = 强制无色。"""
    global _color
    _color = mode


def color_enabled(stream=None):
    """当前是否应该输出颜色。

    优先级：环境变量 NO_COLOR > set_color() 的设置 > 是否为终端。
    stream 为本次输出的目标流（默认 stderr）。
    """
    if os.environ.get("NO_COLOR"):
        return False
    if _color is not None:
        return _color
    try:
        return (stream or sys.stderr).isatty()
    except AttributeError:
        return False


def paint(text, name, stream=None):
    """给 text 套上颜色，例如 paint("error", "red")。

    如果当前不需要颜色，原样返回 text，不会插入任何转义码。
    """
    if not color_enabled(stream):
        return text
    return _CODES[name] + text + _CODES["reset"]


def _format_loc(loc):
    """把位置信息格式化成 gcc 风格的前缀。

    loc 可以是：
        None                     -> 不用位置（前缀用 PROG）
        "a.nb"                   -> "a.nb: "
        ("a.nb", 3)              -> "a.nb:3: "
        ("a.nb", 3, 7)           -> "a.nb:3:7: "
    """
    if isinstance(loc, (tuple, list)):
        # 过滤掉 None，这样 ("a.nb", 3, None) 也会得到 "a.nb:3:"
        return ":".join(str(p) for p in loc if p is not None) + ": "
    return str(loc) + ": "


def _emit(level, msg, loc=None, stream=None):
    """所有消息的统一出口：拼出 "<位置><颜色>级别: </颜色><消息>" 并写一行。

    level 必须是 _LEVELS 里的键。
    stream 为 None 时写 stderr；每次写完 flush，保证出错时消息不丢。
    """
    stream = stream or sys.stderr
    # 有位置就 "a.nb:3:7: "，没有就 "nblc.py: "
    head = _format_loc(loc) if loc else PROG + ": "
    # 只给 "error: " 这几个字上色，消息正文保持默认颜色，更易读
    stream.write(head + paint(level + ": ", _LEVELS[level], stream)
                 + msg + "\n")
    stream.flush()


def error(msg, loc=None, stream=None):
    """打印 error 消息（红色加粗），并让错误计数 +1。"""
    global _errors
    _errors += 1
    _emit("error", msg, loc, stream)


def warning(msg, loc=None, stream=None):
    """打印 warning 消息（黄色加粗），并让警告计数 +1。"""
    global _warnings
    _warnings += 1
    _emit("warning", msg, loc, stream)


def note(msg, loc=None, stream=None):
    """打印 note 消息（青色），通常跟在 error/warning 后面做补充说明。"""
    _emit("note", msg, loc, stream)


def debug(msg, loc=None, stream=None):
    """打印 debug 消息（蓝色），只有 -V 打开时才输出。"""
    if _debug:
        _emit("debug", msg, loc, stream)


def _plural(count, word):
    """拼出 "1 error" / "2 errors" 这样的词。"""
    return "%d %s%s" % (count, word, "" if count == 1 else "s")


def summary(stream=None):
    """退出前打印一句统计，例如 "nblc.py: 2 errors, 1 warning"。

    没有任何 error/warning 时什么都不打印；有 error 时整句用红色，
    只有 warning 时用黄色。调用方负责在 main() 返回前调用一次。
    """
    if not _errors and not _warnings:
        return
    parts = []
    if _errors:
        parts.append(_plural(_errors, "error"))
    if _warnings:
        parts.append(_plural(_warnings, "warning"))
    stream = stream or sys.stderr
    # 有错就红，只有警告就黄
    color = "red" if _errors else "yellow"
    stream.write(paint(PROG + ": " + ", ".join(parts), color, stream) + "\n")
    stream.flush()


def counts():
    """返回目前的 (错误数, 警告数)。"""
    return _errors, _warnings


def reset_counts():
    """清零计数，方便一次编译结束后重新开始。"""
    global _errors, _warnings
    _errors = _warnings = 0


def panic(msg):
    """编译器内部不变量被打破时使用（spec/04-interfaces.md §7）。

    与 ``error()`` 的分工：
        * 用户源码有问题  -> ``error()``，退出码 1；
        * 编译器自己有 bug -> ``panic()``，退出码 2。

    因此这里的消息读起来必须是"走到这里说明编译器有 bug"，不能是
    "你的源码写错了"。panic 不可恢复，写完消息直接以 2 退出。
    """
    stream = sys.stderr
    stream.write(paint(PROG + ": panic: ", "red", stream) + msg + "\n")
    stream.flush()
    raise SystemExit(2)