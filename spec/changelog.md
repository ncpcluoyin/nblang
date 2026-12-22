## feat: stage2 顶层类型别名 type

- `stage2/ast.mud`: 新增 `K_TYPE_ALIAS = 41` 与 `Node.TypeAlias { line, col,
  name, type: NodeType }`，`kind_name` 映射 "TypeAlias"；
- `stage2/parser.mud`: 顶层 `type Name = Type;` 解析、格式化；名称要求大写开头；
- `stage2/typecheck.mud`: 模块预扫描阶段在 enum 注册之后、预声明之前把别名
  `__ann_type(type)` 写入 `__alias_cache`；`__stmt` 忽略 TypeAlias；
- `stage2/lower.mud`: 忽略 TypeAlias（静态擦除）；
- `tests/v4/run.py`: stage2 专属 `type_alias` / `bad_type_alias`；v4 229
  （stage1b 213）；
- bootstrap_new PASS fixpoint（2,673,857 bytes）；tests/run 140；
  compiler_strict 通过；check_static 651/651。

