

## 严格模式

`nblc --strict` 打开全模块严格检查：对入口及所有非 `std/` 模块在模块作用域
全程启用 `strict`（不依赖显式标注），任何类型约束失配在模块结束时以
`type mismatch: strict module has N mismatch(es)` 报错。`std/` 模块保持动态
兼容实现，不受严格模式影响。该开关为隐藏选项，不改变 `-h` 输出。
