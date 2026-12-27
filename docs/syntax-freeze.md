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

## 增量语法与约定（已落地至 `main`）

以下变更均保持与现有核心语义兼容（无新增 `as` / `impl` / `for` 关键字，移除已废弃的 `type` / `new`）：

- **统一 `let` 声明**
  - 类型别名 / 泛型别名：`let Point = record[x: int, y: int];`、`let Flow<Ctx, E> = record[...];`
  - 命名类型集：`let Numeric = <int, float>;`
  - Trait 与泛型 Trait：`let Show = trait[ show: fn(Self) -> str ];`、`let Sink<Item> = trait[ push: fn(Self, Item) -> Self ];`
  - 实现（静态派发，支持泛型目标与 3 档特化优先级）：`let Show<Point> = impl[...];`、`let Show<Option<T: Show>> = impl[...];`、`let Show<T> = impl[...];`、`let Sink<MyBuf, int> = impl[...];`（`record[...]` 实现写法已移除并直接报错；匹配优先级：具体类型 > 复合泛型 > 裸泛型，歧义报错）
  - 内聚 `record[...]` 聚合糖：支持在同一 `record[...]` 内混合声明数据字段（`x: int`）、固有方法/关联函数（`new: lmb ...`、`dist2: lmb (self)<int> { ... }`）与 trait 实现（`Show: impl[...]`、`Sink<int>: impl[...]`）；在 `impl[...]` 和固有方法中 `lmb (self)` 可省略外层目标类型标注。
- **短 lambda 与推断**
  - `lmb (x<int>)<int> { ... }`、`lmb (x) { ... }` 可省略 `let`（可变参数仍显式写 `var`）。
  - 受限无标注 lambda 在参数全部具体化后自动升级为严格检查。
  - `if` / `match` 分支合并统一枚举变体类型变量，支持上下文推断 `result.ok` / `result.err` / `option.none`。
- **管道 `|>` 与写入 `<|`**
  - `|>` 支持占位符 `-`（单 `-` 替位，多 `-` 绑定临时变量防重复求值）。
  - `<|` 优先级低于 `|>`、高于 `=`、左结合：支持 `vec<T>`、`set<T>`（`map<T, int>`）、`Flow<Ctx, E>` / `PureFlow<Ctx>`、`io.Stream` 与自定义 `Sink` trait（`std/core/sink.mud`）。
  - 任何含 `__call: fn(...) -> R` 的 record 可直接调用、接入 `|>` 或隐式转为 `fn`。
- **Workflow 字面量**
  - `flow<Ctx>[...]`（纯链）与 `flow<Ctx, E>[...]`（Result 链，自动提升纯步骤），无需手动 `import`。
  - 支持 `on: hook`、`...sub`、`step if cond` 与 `"name": fn`；纯静态 `x |> flow<Ctx>[...]` 零分配内联展开。
  - `std/core/flow.mud` 提供 `pure_names`、`pure_len`、`pure_run_trace` 与 `Flow<Ctx, E>` / `PureFlow<Ctx>` 别名。
- **`for` 循环增强**
  - 可省略 `let`：`for x in xs { ... }`（可变仍显式写 `var`）。
  - 左闭右开整数区间：`for i in a..b { ... }`、`for i in a..b:step { ... }`（负步长从 `b - 1` 倒着走到 `>= a`；步长为 0 不执行）。
  - 带下标迭代：`for i, x in expr { ... }`（兼容数组 / `vec` / 字符串 / `map` 与整数区间）。
- **模块导入糖**
  - `import "std/core/io";`、`import wf: "std/core/flow";`、`import [ "std/core/vec", res: "std/core/result", ];`（无 `as` 关键字）。
- **进程退出码**
  - `main` 返回 `int` 时透传为系统进程退出码；返回 `null` 或非 `int` 时返回 `0`。
