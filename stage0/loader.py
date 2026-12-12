# -*- coding: utf-8 -*-
"""已废弃：v0.9 的 token 层 include 展开。

规范 v1.0 起 `include` 被模块系统取代（spec/changelog.md v1.0），
stage0 的实现改为：

    lexer.py  词法
    modules.py 扫描期：模块名解析、导出表、依赖图、入口
    parser.py 语法分析与 AST
    codegen.py C 生成
    nblc.py  命令行与流水线

这个文件只是历史残留，不参与编译，也没有任何模块 import 它。
"""

_ = """历史说明：v0.9 的 loader 在 token 层拼接 include 的文件，
把所有文件融进一个扁平作用域。这正是 v1.0 删除它、换成模块系统的原因。"""