## feat: stage2 显式泛型调用类型实参

- `stage2/ast.mud`: `Node.Call` 新增 `type_args: arr<NodeType>`；
- `stage2/parser.mud`: 新增 `__looks_like_generic_call`，后缀 `<...>(`
  解析为带类型实参调用并调用 `__call(..., targs)`；`-ast` 格式化输出
  `callee<types>(args)`；普通调用补 `[]`；
- `stage2/typecheck.mud`: Call 记录标注同步 `type_args`；`__call` 在
  `type_args` 非空时校验目标为泛型函数、类型实参数量匹配、类型实参经
  `__ann_type` 后满足泛型变量 mask 约束，并用实际类型替换参数/返回类型
  （不再新生变量推断）；非泛型函数带类型实参报 type mismatch；
- `stage2/lower.mud`: Call 记录标注同步 `type_args`；
- `tests/v4/run.py`: stage2 专属 `explicit_call_type_args` /
  `bad_explicit_call_type_arg`；v4 231（stage1b 213）；
- bootstrap_new PASS fixpoint（2,683,466 bytes）；tests/run 140；
  compiler_strict 通过；check_static 652/652。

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

