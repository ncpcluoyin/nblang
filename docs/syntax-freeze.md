# nblang v4 静态语法冻结基线（Library Syntax 1.0）

状态：**冻结**（自 v4.94 起）。冻结期内不再修改现有语法语义、优先级或保留字；
后续只允许：

- 修复严重语法/类型检查 bug；
- 不改变已有源码写法的内部实现（GC、单态化、性能）；
- 明确标注为增量的可选糖，且不得破坏已有源码。

## 核心类型与声明

- `record[field: Type, ...]`
- `type Name = Type;`
- `type Name<T: Bound, ...> = record[...]`（支持递归与泛型递归）
- `type Name = new Underlying;` / `type Name<T> = new ...`（名义 newtype）
- `enum Name { Variant = tag { field: Type, ... }, ... }`
- `enum Name<T: Bound> { ... }`（支持递归泛型枚举）
- 命名类型集约束：`type Numeric = <int, float>;`
- 顶层 `export name, TypeName;`（类型名可导出）

## 函数与泛型

- lambda：`lmb (let p<T>, var q<T>)<T,...> { ... }`
- `()`, `{}`, `<>` 三段任意顺序、各最多一次
- 显式泛型参数：`lmb<T, U: <int,float>>(...)`
- 调用点推断与显式类型实参：`f<int, str>(...)`
- 类型集合：`<int, float>`；可空仅引用类型：`T?`

## 表达式与语句

- 控制流：`if/else`、`while`、`for let/var x in iter`、`match`
- 模式：整数字面量、浮点、字符串、`null`、`_`；枚举按整数 tag 匹配并检查穷尽性
- 运算符/优先级/比较/逻辑保持 00 §2；不引入链式比较
- 字段赋值：`r.f = v`；可空收窄：`is null` / `is not null`，比较必须用 `is`
- `?` 错误传播（Result/Option 注解函数内）
- `defer expr;`：块作用域 LIFO，return/break/continue 前执行
- UFCS 糖：`x.f(args)` / `x.f<T>(args)` => 顶层 `f(x, args)` / `f<T>(x, args)`
- 管道糖：`x |> f` / `x |> f(a)` 低优先级左结合
- FFI：`c_bind_func/value/field/field_set/deref/deref_set/alloc`
- 模块：`import("...")` 仅顶层 `let x = import(...)`；`export` 每模块一条

## 保留字（不可作为绑定/参数/字段名）

`lmb let var return break continue if else while for in match record and or not is null import export c_header c_link c_bind_func c_bind_value c_bind_field c_bind_field_set c_bind_deref c_bind_deref_set c_bind_alloc enum type defer`

## 标准库语法约定

- `Option<T>`：`some/none/is_some/is_none/unwrap/...`
- `Result<T,E>`：`ok/err/is_ok/is_err/unwrap/.../map/and_then/or_else/...`
- `gc`：`enable/limit/collect/on/live/count`
- 后续新增 std 函数追加在文件末尾，不改变已有 panic 行号。
