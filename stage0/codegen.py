# -*- coding: utf-8 -*-
"""已废弃：v3.7 时代的"一步生成 C"后端。

v3.13 起流水线拆成两级（spec/04-interfaces.md §3）：

    AST --lower.py--> 降级语句序列 --emit_c.py--> C 文本

- 名字解析/槽位/临时变量编号在 `lower.py`；
- 只负责排版与顶层声明的 `emit_c.py`；
- C 运行时改为独立编译单元（`runtime/nbrt.h` + `runtime/nbrt.c` → nbrt.o）。

这个文件只是历史残留，不参与编译，也没有任何模块 import 它。
"""

_ = "see stage0/lower.py and stage0/emit_c.py"