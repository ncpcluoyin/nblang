## feat: stage2 显式泛型约束类型集

- `stage2/ast.mud`: `Node.Lambda` 新增 `generic_bounds: arr<arr<NodeType>>`；
- `stage2/parser.mud`: 显式泛型参数支持 `T: <T1,T2,...>` 约束（嵌套 `>>`
  拆分），`__parse_generic_params` 返回 names/bounds，`-ast` 输出保留约束；
- `stage2/typecheck.mud`: 新增 `__bound_mask` 将约束类型集映射为 kind 掩码，
  在 `__make_sig` 为显式泛型变量设置初始 mask；调用点实例化已复制 mask，
  约束参数失配会被拒绝；
- `stage2/lower.mud`: lambda 记录注解同步 `generic_bounds` 字段；
- `tests/v4/run.py`: stage2 专属 `explicit_generic_bounds` /
  `bad_explicit_generic_bound_arg`；v4 227（stage1b 213）；
- bootstrap_new PASS fixpoint（2,666,471 bytes）；tests/run 140；
  compiler_strict 通过；check_static 650/650。

