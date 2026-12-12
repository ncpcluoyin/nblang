# -*- coding: utf-8 -*-
"""已废弃：v0.9 的内建实现名占位。

现在的 std 全部是 .mud 模块（lib/std.mud、lib/std/core/*、lib/std/c/*），
运行时只提供 nb_* 原语；两者通过 `c_bind_func` 声明对接（spec/02-builtins.md）。

这个文件只是历史残留，不参与编译，也没有任何模块 import 它。
"""

_ = "see std/core/*.mud and runtime/nbrt.c"