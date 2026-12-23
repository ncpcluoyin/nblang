

## 标签联合 / enum（stage2）

stage2 支持顶层 `enum` 声明（带显式整数 tag 的记录变体联合）：

```
enum Shape {
  Circle = 0 { radius: int },
  Square = 1 { side: int },
}
```

- 每个变体的运行时表示是 record，字段依次为隐式 `k: int`（值等于声明的
  tag）以及变体声明的字段；构造使用普通 record 字面量且 `k` 为可静态求值
  的整数常量（字面量或模块级整数常量，例如 `ast.K_*`），其字段名/顺序
  与某个变体一致才可赋给该 enum 类型；
- 类型标注 `Shape` 解析为所有变体的并集类型；`__compat`/`__unify` 支持
  具体变体 record 与 enum 的双向兼容，以及 enum 子集联合；
- 字段访问：并集下仅允许所有剩余变体共有的字段（如 `k`）；通过
  `if s.k == 0 { ... }` / `if s.k != 0 { ... }` 对 `s` 做标签收窄，then/else
  分支分别收窄到对应变体（支持 `and`/`or` 组合标签条件；无 else 且 then
  以 `return`/`break`/`continue` 结束时，收窄后的补集永久写回当前块）；
  未收窄访问变体专有字段报 `record has no field`；
- 变量赋值/返回中 `Shape` 与错误 tag 或字段形状的 record 不兼容，报
  `type mismatch: ... (enum vs rec)`；
- stage1b 自举编译器已同步 enum 解析/类型检查、标签收窄与 nullable 收窄
  （AST 节点 kind 为字符串 `"EnumDecl"`/`"Logical"` 等适配），用于后续
  编译器源码迁移；`enum_tag_narrow`/`bad_enum_field`/
  `bad_enum_ctor_mismatch` 当前为 stage2 专属回归。


## 编译器 strict 状态（v4.62）

stage2 编译器源码（`stage2/nblc.mud` 及其全部依赖模块）可通过
`nblc stage2/nblc.mud -I stage2 --strict -c` 严格检查：AST 统一使用
`ast.mud` 的递归 `Node`/`NodeType` 枚举并全部参数/返回类型化；parser /
lower / typecheck / modules / emit_c 的动态字段访问与反射遍历（`nb_field`、
`rec.field`、`type.type_of`）已移除；`--strict` 下无 mismatch / unresolved。
显式泛型单态化与编译器内部运行时表示去装箱仍未完成。

## 显式泛型参数（stage2，v4.65 第一版）

- 语法：`lmb<T, U>(let x<T>, let y<U>)<T> { ... }`；`<T, ...>` 必须出现在
  `lmb` 之后且参数列表 `(` 之前；`<...>` 出现在参数之后或函数体之后时
  仍表示返回类型集合/返回类型；
- 按 lambda 位置建立独立作用域，显式类型参数为独立类型变量，不与模块级
  隐式大写类型变量缓存混用；
- 泛型体静态检查时，对类型变量的操作约束记录到其 mask（例如 `x + 1`
  约束 T 为数值），调用点会复制该 mask 进行参数兼容性检查；
- 调用点对显式泛型函数做新鲜实例化：参数/返回类型中的泛型变量替换为
  本次调用的新类型变量，从实参推断并拒绝失配（`id("s")` 不能赋给 `int`）；
- 约束语法：`lmb<T: <int,float>>(let a<T>, let b<T>)<T> { ... }`；约束可写
  在任意显式泛型参数后，类型集沿用 `<T1,T2,...>` 语法，映射为类型变量的
  kind 掩码，调用点实例化时复制并检查；无约束参数可从函数体操作推导 mask；
- 调用点显式类型实参：`f<int>(x)` / `f<A, B>(x, y)`；类型实参数量必须匹配
  泛型参数数量，每个类型实参需满足对应泛型变量 mask 约束；参数/返回类型用
  实际类型实参实例化；
- 当前限制：尚未支持泛型 record/enum 声明与单态化代码生成；运行时仍使用
  擦除到 `NbVal` 的表示。

## UFCS 方法调用糖（stage2，v4.88）

- 当 `f` 是本模块顶层绑定/函数，且接收者不是 import 模块别名时，
  `x.f(args...)` 在解析期脱糖为 `f(x, args...)`；
- `mod.f(args...)` 仍按模块调用处理；没有方法定义/重载/分派语义，只是
  普通函数调用的语法糖；
- 支持泛型显式实参：`x.f<int>(args...)` 脱糖为 `f<int>(x, args...)`。

## defer 作用域清理糖（stage2，v4.89）

- 块内 `defer expr;`：按 LIFO 在当前块正常结束、`return`、`break`/
  `continue` 离开块前执行；`defer` 为保留字；
- parser 期脱糖为普通 Let/ExprStmt/Return，不新增 AST kind；块尾值保持。

## `?` 错误传播（stage2，v4.90）

- 外层函数返回 `Result<T,E>` 或 `Option<T>` 时，`expr?` 遇到 Err/None
  立即返回错误/空值，否则得到内部 `value`；与 `defer` 配合先执行清理；
- parser 期脱糖，支持直接 Result/Option 返回标注以及同文件 `type Name =
  Result<...>/Option<...>;` 别名，其他返回类型报错。

## 管道运算符 `|>`（stage2，v4.92）

- 低优先级左结合：`x |> f` => `f(x)`；`x |> f(a)` => `f(x, a)`；
- 和普通按位或 `|` 区分（仅当 `|` 后紧跟 `>` 才是管道）。

## 语法冻结基线（v4.94）

- 冻结清单与保留字见 `docs/syntax-freeze.md`（Library Syntax 1.0）；
- 冻结后语法只做兼容增量或严重 bug 修复；GC 默认化、单态化、性能优化
  不得改变已有源码语义；新增 std 函数继续追加在文件末尾。

## `for` 迭代 map / vec（v4.96）

- `for let x in arr` / `str` 原有；
- `for let k in map`：按插入序迭代键（str）；`for let x in vec`：按序迭代元素；
- 语法不变，运行时按 record 形状识别 map（keys/vals/slots/size）与
  vec（blocks/size），typecheck 推导元素类型。

## 标准库 sort（v4.97）

- `std/core/sort`：`sorted_by(xs, cmp)` 返回排序后的新数组（稳定自底向上归并排序）；
  `ints(xs)` 升序整型数组；`strs(xs)` 升序字符串数组（基于 `string.compare`）；
  std 模块全部通过 stage2 strict 检查。

## 标准库 set（v4.100）

- `std/core/set`：泛型集合（map<T,int> 封装），保留插入序，支持 int/str 等键；
- 接口：`new/add/has/remove/len/is_empty/keys/clear/clone/
  from_arr/union/intersect/difference/is_subset/is_superset/equals/filter/
  for_each`。

## 显式泛型有限标量特化（v4.101）

- `lmb<T: <int,float>>(...)` 等具体标量类型集约束在 lower 展开为特化域，
  生成去装箱参数的专用函数；直接调用按实参静态类型分派，无法判定回退
  通用版本；
- 无界显式泛型（参数/返回类型直接为 `T` 且调用点实参为标量）也会按调用点
  收集的标量类型集特化（typecheck `fn_pos` → `auto_types` → lower 特化）；
  即使只有单一标量类型调用也会生成专用版本（`g:` key）；
- 命名类型集约束（`type Numeric = <int,float>;` 后 `lmb<T: Numeric>`）在
  lower 从模块类型别名展开为具体标量域并特化；
- 保留 NbVal ABI 与通用回退路径；容器/record 泛型及完整去装箱仍待后续。

## Result 组合子补充（v4.107）

- `std/core/result` 新增 `to_array`、`contains`、`flatten`；
- 与既有 `ok/err/is_ok/is_err/unwrap/.../map/map_err/and_then/or_else/...`
  共同构成 Result 静态错误处理 API。

## map 泛型键（v4.108）

- `std/core/map` 键类型泛型化为 `K`；int 键走乘法哈希，str 键走 FNV-1a，
  其余类型仍走线性比较慢路径；插入/重建/查找路径共用哈希槽逻辑；
- 支持 `from_arrays(keys, vals)` 构造。

## array 函数式辅助（v4.109）

- `std/core/array` 新增 `map_arr/filter/reduce/for_each`，支持泛型 T/U 与
  函数值参数（`fn(T)->U`、`fn(U,T)->U` 等）。

## vec 函数式辅助（v4.110）

- `std/core/vec` 新增 `from_arr` 构造；`map_vec/filter_vec/reduce_vec/for_each_vec`，与
  `array` 对应辅助对齐，返回新的 vec 或累积值；
- `array`/`vec` 各新增 `any(xs,pred)` / `all(xs,pred)`。

## 类型导出（stage2，v4.78）

- `export` 名单允许包含顶层 `type`/`enum` 声明名，例如
  `export Point, make;`；类型名通过导出校验，但不会作为运行时模块记录字段
  或 C 导出符号；非法名字仍报错。

## newtype 名义新类型（stage2，v4.74）

- 语法：`type UserId = new int;`；与底层类型名义不同，赋值需要显式 cast：
  `let u<UserId> = 5<UserId>; let n<int> = u<int>;`；
- cast 到 newtype 检查源类型与底层类型兼容；cast 到内置类型时解包 newtype
  底层；newtype 之间仅同一 newtype 兼容，不能隐式转换；
- 泛型 newtype：`type Box<T> = new record[value: T];`；实例按名称+实参类型
  id 缓存，`Box<int>` 与 `Box<str>` 是不同名义类型；
- 同一 newtype 且底层为数值/字符串时支持算术/一元负号/比较运算，结果保持
  名义类型；不同 newtype 或与底层混用报错；
- 运行时表示与底层一致（擦除为 NbVal）。

## 枚举 match 标签匹配与穷尽性（stage2，v4.87）

- 对枚举值写 `match e { 0 -> ..., 1 -> ..., _ -> ... }`：整数字面量按枚举
  变体 tag（隐式 `k` 字段）匹配；`_` 覆盖剩余；
- strict 模式下校验 tag 属于枚举，且无 `_` 时必须覆盖所有变体，否则报
  `non-exhaustive enum match (missing tag N)`；非 int/`_` 模式报错。

## 泛型枚举声明（stage2，v4.71）

- 语法：`enum Maybe<T> { None = 0 { }, Some = 1 { value: T } }`；使用时写
  `Maybe<int>` / `Maybe<str>`；
- 解析类型标注时按实参实例化枚举变体并集：各变体 record 的字段类型替换为
  实参类型，保留隐式 `k` 与显式 tag；支持 `if m.k == 1 { m.value }` 标签收窄；
- 泛型枚举实例按名称+实参类型 id 缓存；支持递归泛型枚举（如
  `Tree<T> { Branch { left: Tree<T>, right: Tree<T> } }`），首次实例化用
  占位节点避免递归无限展开。

## 类型别名（stage2，v4.68）

- 顶层 `type Name = Type;`，`Name` 以大写字母开头；
- 别名在模块预扫描阶段（enum 注册之后、声明预解析之前）解析并写入
  `__alias_cache`，可用于参数/返回/局部/字段类型标注；
- 泛型类型别名：`type Pair<A, B> = record[first: A, second: B];`，使用时写
  `Pair<int, str>`；解析时把实参求值后作为作用域内类型变量递归解析别名
  body；非泛型别名可引用泛型别名实例；
- 泛型参数可带类型集约束：`type NumPair<A, B: <int,float>> = ...;`，
  别名、枚举、newtype 声明均支持；实例化时检查实参 kind mask 是否满足约束；
- 命名类型集约束：`type Numeric = <int, float>;` 后可写
  `lmb<T: Numeric>(...)` 或 `type Pair<A, B: Numeric> = ...;`；约束别名解析
  为成员类型 kind mask 的并集；
- 别名实例按名称+实参类型 id 缓存；支持非泛型与泛型递归 record 别名
  （`type Node = record[value:int, next: Node?];` 与
  `type List<T> = record[value:T, next: List<T>?];`），实例化时先建占位
  K_REC 节点再回填字段类型；
- 静态擦除，不产生运行时结构；`-ast` 输出保留 `type Name = Type;` /
  `type Name<A, B> = ...;`。

## 严格模式

stage2 默认开启严格检查：`strict` 默认值为 2，对入口、所有非 `std/` 模块以及
`std/` 模块在模块作用域全程启用 `strict`（不依赖显式标注），任何类型约束失配
在模块结束时以 `type mismatch: strict module has N mismatch(es)` 报错。
隐藏选项 `--strict` 同样置 2，`--loose` 将严格级别降回 0（legacy 宽松兼容），
`--strict-std`（等级 2）与默认一致。这些隐藏开关不改变 `-h` 输出。


## Option<T>

内建静态值类型 `Option<T>`（与引用可空 `T?` 区分）：

- 运行时表示：`some(x) -> record[has: 1, value: x]`，`none() ->
  record[has: 0]`；std/core/option 已改为泛型静态标注实现，typechecker 对
  Option 与这两种运行时 record 形状做兼容，并支持 `.has/.value` 静态字段访问；
- 静态签名（typechecker 特判 `std/core/option`）：
  - `some(T) -> Option<T>`，`none() -> Option<var>`
  - `is_some(Option<T>) -> int`，`is_none(Option<T>) -> int`
  - `unwrap(Option<T>) -> T`，`unwrap_or(Option<T>, T) -> T`
  - `unwrap_or_else(Option<T>, fn() -> T) -> T`
  - `map(Option<T>, fn(T) -> U) -> Option<U>`
  - `map_or(Option<T>, U, fn(T) -> U) -> U`
  - `map_or_else(Option<T>, fn() -> U, fn(T) -> U) -> U`
  - `zip(Option<A>, Option<B>, fn(A, B) -> C) -> Option<C>`
  - `to_array(Option<T>) -> arr<T>`
  - `filter(Option<T>, fn(T) -> int) -> Option<T>`
  - `expect(Option<T>, str) -> T`
  - `and_then(Option<T>, fn(T) -> Option<U>) -> Option<U>`
  - `or_else(Option<T>, fn() -> Option<T>) -> Option<T>`
  - `or_with(Option<T>, Option<T>) -> Option<T>`
  - `xor(Option<T>, Option<T>) -> Option<T>`
  - `flatten(Option<Option<T>>) -> Option<T>`
- 标注/赋值/函数返回递归检查元素类型；
- 容器/IO Option 接口：`io.read_byte_opt(int) -> Option<int>`、
  `io.read_line_opt(int) -> Option<str>`、`map.get_opt/remove_opt -> Option<V>`、
  `map.put_if_absent(m,k,v) -> int`、`map.get_or(m,k,default) -> V`、`map.is_empty/clear/values/clone/extend`、
  `vec.get_opt/pop_opt -> Option<T>`、
  `vec.get_or(v,i,default) -> T`、`vec.first/last/min/max/sum/product/find_opt/find_last_opt/slice/clone/concat/unique`、`vec.first_opt/last_opt -> Option<T>`、
  `string.trim_chars/trim_start_chars/trim_end_chars/reverse/split_at/is_digit/is_alpha/is_alnum/is_ascii/is_lower/is_upper/is_whitespace/byte_at/char_at`、`vec.is_empty/clear/fill/resize/extend/reverse/sort/sorted/swap/contains/index_of/last_index_of/count/insert_at/remove_at`、`array.at_opt(v,i) -> Option<T>`、
  `array.get_or(a,i,default) -> T`、`array.first_opt/last_opt -> Option<T>`、
  `type.is_int/is_float/is_num/is_str/is_arr/is_rec/is_null/is_function/is_handle -> int`、`array.is_empty -> int`、`array.reverse`、`array.swap/fill/sort/sorted/reversed/first/last/min/max/sum/product/find_opt/find_last_opt/index_of/last_index_of/contains/count/copy/concat/unique`、`fs.read_file_opt(str) -> Option<str>`、`fs.read_lines(str) -> arr<str>`、`fs.write_lines(str,arr<str>)`、`fs.append_file/copy_file(str,str)`、`fs.remove_file(str) -> int`、`fs.rename_file(str,str) -> int`、`fs.file_size(str) -> int`、
  `string.find_opt/rfind_opt -> Option<int>`、
  `string.parse_int_opt -> Option<int>`、`string.parse_float_opt -> Option<float>`。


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

## 严格模式修复与统计

- 严格模块结束时未解析类型报错归属实际模块（`mr.mod`），不再误用循环末尾
  的 `st.mod_name`；
- `__unify_d` 对两个 mask 均为 0 的未绑定 var 直接合并（避免 c_bind poly
  原语互调、`std/core/vec` 等产生假 mismatch）；
- `__string_call` / `__io_call` / `__fs_call` / `__map_call` / `__vec_call`
  等模块特判集中提供静态签名；`__call` 仅在 `Field(Sym, ...)` 时走模块
  分派，并按高频模块排序。

## 运行时快路径（v4.1）

- `runtime/nbrt_data.c`：`nb_vec_push`（shape 字段下标缓存 + 32 分块位运算 +
  批量补块）、批量 `nbx_fill_vals` 填充、数组拷贝 memcpy、`nb_at_opt` 静态
  Option shape；
- `runtime/nbrt_value.c`：`nb_format_fast` 单扫描 + 上界分配 + 无花括号/`"{}"`
  快路径、`nbx_str_copy`/`nbx_cstr_copy` memcpy、`nbx_cstr_arg` memchr；
- `runtime/nbrt_gc.c`：对象表与排序临时缓冲按需扩容复用、空闲块复用、基数
  排序、`NB_GC=stress`；**v4.93 起默认启用**（`nbx_gc_on=1`，`NB_GC=0/off`
  关闭，`NB_GC=<bytes>` 设阈值）；保守非移动 stop-the-world mark-sweep，
  默认阈值 64MB 并自适应放宽到 `max(64MB, live/2)`（显式 `NB_GC=n` /
`gc.limit(n)` 为固定阈值），生成程序启动时注册栈基址与全局根；
- `tools/prof.py`：链入 `nbrt_gc` 对象，支持 POSIX 采样剖析。

## 字符串便利 API（v4）

`std/core/string` 除原有 `format/join/find/split/parse_int/parse_float/to_string/slice`
外，静态签名的追加接口：

- 查找：`find_opt/rfind/rfind_opt/contains/count/starts_with/ends_with/remove_prefix/remove_suffix`
- 变换：`trim/trim_start/trim_end/replace/replace_first/repeat/split/split_once/splitn/split_whitespace/lines/chars/bytes/is_empty/pad_left/pad_right`
- 大小写：`to_upper/to_lower`
- 数值 Option：`parse_int_opt -> Option<int>`、`parse_float_opt -> Option<float>`
- 所有新增函数末尾追加于 `string.mud`，保持既有函数行号（冻结 panic 行号稳定）。
