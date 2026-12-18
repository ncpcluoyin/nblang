

## 严格模式

`nblc --strict` 打开全模块严格检查：对入口及所有非 `std/` 模块在模块作用域
全程启用 `strict`（不依赖显式标注），任何类型约束失配在模块结束时以
`type mismatch: strict module has N mismatch(es)` 报错。`std/` 模块保持动态
兼容实现，不受严格模式影响。该开关为隐藏选项，不改变 `-h` 输出。


## Option<T>

内建静态值类型 `Option<T>`（与引用可空 `T?` 区分）：

- 运行时表示：`some(x) -> record[has: 1, value: x]`，`none() ->
  record[has: 0]`，由 `std/core/option` 提供动态实现；
- 静态签名（typechecker 特判 `std/core/option`）：
  - `some(T) -> Option<T>`，`none() -> Option<var>`
  - `is_some(Option<T>) -> int`，`is_none(Option<T>) -> int`
  - `unwrap(Option<T>) -> T`，`unwrap_or(Option<T>, T) -> T`
- 标注/赋值/函数返回递归检查元素类型；
- `io.read_byte_opt(int) -> Option<int>`（保留 `read_byte` 旧 null 行为）。
