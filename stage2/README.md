# stage2 — v4 新语法主线编译器

目标：把编译器本体迁移到 v4 静态新语法（`<T>` 标注、`Option<T>`、
`vec<T>`、`map<K,V>`、静态 record），用冻结的 `stage1b` 作为 bootstrap 锚点。

迁移顺序：`lexer → parser → typecheck → lower → emit_c`，每迁一个模块保持
`stage2` 可编译、可自举。

固定点回归：

    python tests/bootstrap_new.py
