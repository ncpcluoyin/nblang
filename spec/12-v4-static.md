

## 严格模式

`nblc --strict` 打开全模块严格检查：对入口及所有非 `std/` 模块在模块作用域
全程启用 `strict`（不依赖显式标注），任何类型约束失配在模块结束时以
`type mismatch: strict module has N mismatch(es)` 报错。`std/` 模块保持动态
兼容实现，不受严格模式影响。隐藏选项 `--strict-std` 进一步把 `std/` 模块也
纳入严格检查，用于逐个迁移 std 模块。该开关不改变 `-h` 输出。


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


## GC 兼容性注记

GC 需要生成代码在 `main` 中调用 `nb_gc_set_stack_base(&argc)` 并注册
`nbx_globals`。stage0 编译器冻结，不生成这两个调用；因此用 stage0 编译出来
的旧二进制不会执行 GC 收集（`nb_gc_collect` 在未设置栈基址时直接返回 0），
避免保守扫描缺失误回收。要验证 GC 行为，请使用 stage1b 编译器生成的二进制。

## c_bind_* 静态签名

`c_bind_*` 不只是动态桥接：绑定的类型由声明静态确定。

- `c_bind_func(sym, [roles], ret)`：按角色表映射参数/返回类型
  （`int/float/str/cstr/handle/none/status/bytes/int_ptr/float_ptr/out_bytes/out_buf`）；
- `c_bind_value(sym, ret)`：返回对应角色类型；
- `c_bind_field` / `c_bind_field_set` / `c_bind_deref` / `c_bind_deref_set`
  固定为 `fn(handle) -> T` / `fn(handle, T) -> null`；
- `c_bind_alloc` 为 `fn() -> handle`；
- runtime 原语（`value` 角色无法表达的）在 `__bind_func_type` 中登记静态
  签名：`nb_len/nb_at/nb_at_opt/nb_set_at/nb_filled/nb_arr_grow/nb_slice/
  nb_keys/nb_has_field/nb_field/nb_set_field/nb_join/nb_join_n/nb_from_bytes/
  nb_character/nb_to_string_float/nb_parse_float/nb_format_ok/nb_format_fast/
  nb_vec_to_arr/nb_open/nb_close/nb_read_fd/nb_write_fd/nb_isatty/
  nb_is_str/nb_environment/nb_arguments/nb_executable_path/nb_exit/
  nb_file_exists/nb_to_float/nb_to_int/nb_panic/nb_type_of`。
- 跨模块导出这些 c_bind 绑定时，模块记录里的类型同样来自上述静态签名。
