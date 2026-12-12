# -*- coding: utf-8 -*-
"""已废弃：v0.9 的"编译期内建表"。

规范 v1.1 起编译器里不再有"名字 → 语义"的表（spec/02-builtins.md §0）：
所有名字都是普通绑定，`say`、`length` 之类都是 .mud 模块里的普通函数
（见 lib/std/），编译期只需要认识 `c_bind_func` 这一种外部声明。

这个文件只是历史残留，不参与编译，也没有任何模块 import 它。
"""

BUILTINS = {}          # 空表：现在的内建来自 lib/std/*.mud