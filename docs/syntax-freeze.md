# nblang 语法规范（统一 `let` 版）

状态：**当前主线规范**（零新增 `type` / `new` / `trait` / `impl` / `as` / `template` / `comptime` 保留字）。

核心设计哲学：**统一（Unity）** —— 凡是语义上属于“声明一个绑定”的东西都统一使用 `let`，通过上下文元标注或表达式结构区分值、类型、Trait 与实现。

## 1. 保留字（不可作为绑定 / 参数 / 字段名）

`lmb let var return break continue if else while for in match record and or not is null import export c_header c_link c_bind_func c_bind_value c_bind_field c_bind_field_set c_bind_deref c_bind_deref_set c_bind_alloc enum defer`

> `type`、`trait`、`impl`、`flow` 均为**上下文词**，不是保留字：
> - `type` / `trait` / `impl` 仅在顶层 `let` 的声明期元标注 `<type>` / `<trait>` / `<impl>` 中识别；
> - `trait[...]` / `impl[...]` 仅在右值位置识别；
> - `flow<...>[...]` / `flow[...]` 仅在 workflow 字面量位置识别；
> - 它们仍可正常用作普通变量名、参数名或字段名。

## 2. 统一 `let` 与声明期元标注

### 2.1 显式元标注（推荐，支持任意大小写命名）

```nblang
;; 类型别名、record、类型集、泛型类型
let user_id<type> = int;
let numeric<type> = <int, float>;
let point<type> = record[ x: int, y: int ];
let box<T><type> = record[ val: T ];

;; 可选：<trait> 与 <impl>（写了则强制校验右侧）
let show<trait> = trait[
  show: fn(Self)<str>,
];
let show<point><impl> = impl[
  show: lmb (self)<str> { string.format("({},{})", [self.x, self.y]) },
];
```

边界规则：
- `<type>` / `<trait>` / `<impl>` **仅允许用于顶层 `let`**；`var x<type> = ...` 或函数/块内使用直接编译期报错。
- `<type>` / `<trait>` / `<impl>` **不是运行时值类型**，不能用于变量/参数/返回值标注。
- 标注与右侧不匹配（如 `let x<type> = 1;`、`let s<trait> = record[...];`、`let s<point><impl> = record[...];`）直接编译期报错。

### 2.2 命名大小写与无歧义简化

- 语言**不区分大小写约定**，不做“首字母大写即类型声明”的猜测；类型、trait、impl、enum、泛型参数均允许任意大小写。
- 类型声明（`record[...]`、别名、类型集）一律显式写 `<type>`（如 `let point<type> = record[...];`、`let Point<type> = record[...];`）。
- 右侧为 `trait[...]` 或 `impl[...]` 时语法无歧义，`<trait>` / `<impl>` 可选。
- Trait 实现**禁止**使用旧 `record[...]` 写法（会直接编译期报错）。

## 3. Record、宽度子类型与内聚聚合糖

### 3.1 新鲜字面量 vs 已有值
- **新鲜 `record[...]` 字面量**在 `let`/`var` 绑定、函数调用实参、`return` 与 lambda 尾表达式处做**精确字段检查**：多余或缺失字段均硬报错。
- **已有值（变量/参数/返回值）**保持**单向宽度子类型**：字段更多的记录可传给字段更少的期望类型；字段缺失则报错。

### 3.2 内聚 `record[...]` 聚合糖

可在同一个 `record[...]` 内混合声明数据字段、固有方法/关联函数与 trait 实现（纯前端脱糖，零虚表、零额外开销）：

```nblang
let point<type> = record[
  x: int,
  y: int,

  ;; 关联函数 / 固有方法
  new: lmb (x<int>, y<int>)<point> { record[ x: x, y: y ] },
  dist2: lmb (self)<int> { self.x * self.x + self.y * self.y },

  ;; 内聚 trait 实现（也支持泛型 trait，如 Sink<int>: impl[...]）
  Show: impl[
    show: lmb (self)<str> { string.format("({},{})", [self.x, self.y]) },
  ],
];
```

- 在 `impl[...]` 与固有方法中，`lmb (self)` 可省略外层目标类型标注，由编译器按 `Self` 自动补齐。
- 仍保留外部顶层 `let Trait<Target> = impl[...];` 写法，用于给 `int`、`str`、`vec<T>`、`Option<T>` 等类型做开放式扩展。

## 4. Trait 与泛型特化

```nblang
let Show = trait[ show: fn(Self)<str> ];
let Sink<Item> = trait[ push: fn(Self, Item)<Self> ];

let Show<int> = impl[
  show: lmb (self)<str> { string.format("{}", [self]) },
];
let Show<Option<T: Show>> = impl[
  show: lmb (self)<str> {
    if self.has == 0 { "none" }
    else { string.format("some({})", [self.value.show()]) }
  },
];
let Show<T> = impl[
  show: lmb (self)<str> { "<any>" },
];
```

- **3 档特化优先级**：具体类型（`int`） > 复合泛型（`Option<T: Show>`） > 裸泛型（`T`）；同档歧义直接编译期报错。
- 泛型 `impl` 体内调用带约束的 trait 方法（如 `x.show()`）在降低阶段按具体类型单态化为直接静态 C 调用。

## 5. 函数与泛型

- 完整写法：`lmb (let p<T>, var q<T>)<R> { ... }`
- 短 lambda：可省略 `let`，写成 `lmb (x<int>)<int> { ... }` 或 `lmb (x) { f(x) }`（可变参数仍显式写 `var`）。
- `()`、`{}`、`<>` 三段任意顺序、各最多一次。
- 显式泛型参数：`lmb<T, U: <int, float>>(...)`；调用点支持推断与显式实参 `f<int, str>(...)`。
- 基础数值/标量类型（严格区分宽度与符号，零堆装箱，C99 截断/符号扩展）：
  - 有符号整数：`i8`、`i16`、`i32`、`i64`（`int` 默认等价 `i64`，与 `NbVal.u.i` 一致）、`isize`；
  - 无符号整数：`u8`、`u16`、`u32`、`u64`（`uint` 默认等价 `u64`，与 `NbVal.u.u` 一致）、`usize`；
  - 浮点：`f32`、`f64`（`float` 默认等价 `f64`）；
  - 布尔与字符：`bool`（字面量 `true` / `false`）、`char`；
  - 不同宽度或符号之间必须显式 `<T>` 转换（如 `x<i64>`、`x<u32>`、`x<f32>`、`x<bool>`、`x<char>`）；未标注后缀的整数/浮点字面量可按上下文自动适配目标宽度。
- 类型集合：`<int, float>`；可空仅限引用类型：`T?`；错误类型糖：`T!E`（等价于 `Result<T, E>`，底层兼容 `std/core/result`）。
- 自动 `Ok` 提升与 `err(e)`：在返回类型为 `T!E` 的函数或 `step` 内，正常 `return x` 与尾表达式 `x` 自动提升为 `Ok(x)`；失败写 `return err(e)`（局部未绑定 `err` 时脱糖为 `record[k: 1, error: e]`）。
- `??` 恢复运算符（通用于 `Option<T>`、`T!E` 与 `T?`）：
  - `expr ?? default_val`（右侧类型须与解包后的 `T` 一致）；
  - `expr ?? return err("eof")`（为空/出错时提前返回）。
  - 严格区分 `src.next() ?? err("eof")`（类型不匹配报错）与 `src.next() ?? return err("eof")`（合法早返回）。
- 函数类型：`fn(A, B)<R>`（`fn` / `match` / `enum` 仍禁用 `->`；`->` 仅在 `flow { ... }` 编排语境使用）。
- 枚举：`enum Name [ Variant = tag [ field: Type, ... ], ... ]`（外层与字段列表统一用 `[]`，支持泛型与递归，match 检查穷尽性）。
- `match`：`match subject [ pattern: expr, pattern if guard: expr, ... ]`（支持 `match arr[0] [ 1: "a", _: "b" ]` 无歧义解析）。
- 受限无标注 lambda 在参数全部具体化后自动升级为严格检查。

- `let _ = expr;`：显式丢弃表达式返回值（同一作用域允许多次，不进入符号表，不可读取；禁止 `var _ = ...`）。
- 函数/lambda 参数允许 `_`：`lmb (_, y<int>)<int> { y }`、`lmb (_<int>, _<str>, y<int>)<int> { y }`（可重复；禁止 `var _`）。
- `for` 循环变量允许 `_`：`for _ in 0..5 { ... }`、`for _, x in xs { ... }`、`for i, _ in xs { ... }`（覆盖区间、内置容器与 `Source<Item>`；禁止 `var _`）。
- 表达式位置读取 `_` 直接报错（`'_' is only a wildcard pattern, not an expression`）。
- 管道占位符仍统一使用 `-`，不与 `_` 混用。

## 6. 表达式、管道与 Workflow

- 控制流：`if/else`、`while`、`for`、`match`、`defer`（块作用域 LIFO）。
- `for` 循环：
  - 可省略 `let`：`for x in xs { ... }`（可变仍写 `var`）。
  - 左闭右开整数区间：`for i in a..b { ... }`、`for i in a..b:step { ... }`（负步长从 `b - 1` 倒序至 `>= a`；步长为 0 不执行）。
  - 带下标迭代：`for i, x in expr { ... }`（兼容数组 / `vec` / 字符串 / `map`、整数区间以及任意实现 `Source<Item>` trait 的类型）。
  - `Source<Item>` trait（`next: fn(Self)<Option<Item>>`）：非内置可迭代对象若实现 `Source<Item>`，`for` 自动脱糖为 `src.next()` 循环（遇到 `option.none()` 退出）。
- 错误传播与空值：`?`（Result / Option 注解函数内）；`is null` / `is not null`。
- UFCS：`x.f(args)` / `x.f<T>(args)`。
- 管道 `|>`（左结合）：右侧接函数/方法（如 `raw |> parse |> format |> io.stdout.write`），支持占位符 `-`（单 `-` 替位，多 `-` 绑定临时变量防重复求值）。
- 写入 `<|`（优先级低于 `|>`、高于 `=`、左结合）：左侧接 `Sink<Item>` 目标（如 `io.stdout <| (raw |> parse |> format)`）。`io.stdout` / `io.stderr` / `io.stdin` 均为 `io.Stream` (`record[fd: int]`)，提供固有方法 `write(self, s<str>)<Stream>`、`read(self)<str>`、`read_line(self)<str?>`，并通过纯 `record + trait + impl` 实现 `Sink<str>` 与 `Source<str>`（无编译器内置小灶）。注：单向流（如只读 stdin、只写 stdout/stderr）允许将另一方向的方法保持悬空（do-nothing / 返回空或 `option.none()`）。`vec<T>`、`set<T>`（`map<T, int>`）、`Flow<Ctx, E>` / `PureFlow<Ctx>` 保留快速路径。
- 拉取 `Source<Item>`（`std/core/source.mud`）：与 `Sink<Item>` 对称，定义 `next: fn(Self)<Option<Item>>`，提供 `RangeSource`、`VecSource<T>`、`ArrSource<T>`、`StrSource`、`StreamLineSource`。
- Workflow 字面量（无需手动 `import`）：
  - `flow<Ctx>[ f, g ]`（纯链）
  - `flow<Ctx, E>[ step1, "name": step2 if cond, on: hook, ...sub ]`（Result 链，自动提升纯步骤）
  - 含 `__call: fn(...)<R>` 的 record 可直接调用、接入 `|>` 或隐式转为 `fn`。
  - 预绑定 I/O 执行流（`IoFlow<Ctx, In, Out, E>`，`std/core/flow.mud`）：通过强类型函数字段 `read: fn()<Option<In>>` 与 `write: fn(Out)<null>` 预先绑定输入/输出端（支持 `io_new` / `bind_in` / `bind_out` / `with_io` 与 `stream_reader` / `stream_writer` 适配器）；步骤签名为 `fn(Ctx, IoHandle<In, Out>)<Result<Ctx, E>>`，执行到具体步骤时按需显式读写并返回下一步的显式状态 `Result<Ctx, E>`（支持 `Option<T>` 或构造新 `Ctx` 清空字段，兼容 `Result` 短路与 `io_run_trace`）。
- 内存 FIFO 流 `wire<T>`（`std/core/wire.mud`）：
  - 显式构造 `let buf<wire<str>> = wire.new();`，支持 `buf <| x`、`wire.push`、`wire.next`。
- 专属 `step` 语法与类型：
  - `let fetch = step (src<wire<str>>)<str!str> { ... };`（`step` 为上下文词）。
  - 类型为专属 `Step`，**禁止在 `flow { ... }` 外当普通 `lmb` 直接调用**（编译期报错）。
- `flow<E> { ... }` 编排体（无 `<>` 为纯流 `flow { ... }`；`flow`、`hook` 为上下文词）：
  - `;` 分隔语句，`->` 仅在 `flow` 语境表示流注入，支持多进多出（`,` 分隔）与 `-` 匿名直连槽。
  - 支持具名子流嵌套 `sub_flow;`、`if/else` 与 `match [...]` 分支以及 `hook fn;` 观测钩子。
  - 保留原有 `flow<Ctx, E>[...]`、`std/core/flow` API 与 `<|` 末尾线性追加能力完全兼容。

## 7. 模块、FFI 与退出码

- 模块导入糖（无 `as` 关键字）：
  - `import "std/core/io";`
  - `import wf: "std/core/flow";`
  - `import [ "std/core/vec", res: "std/core/result", ];`
- 导出：`export name, TypeName;`（每模块一条）。
- FFI：`c_header`、`c_link`、`c_bind_func`、`c_bind_value`、`c_bind_field`、`c_bind_field_set`、`c_bind_deref`、`c_bind_deref_set`、`c_bind_alloc`。
- 进程退出码：`main` 返回 `int` 时透传为系统进程退出码；返回 `null` 或非 `int` 时返回 `0`。

## 8. 标准库约定

- `Option<T>`：`some` / `none` / `is_some` / `is_none` / `unwrap` / ...
- `Result<T, E>`：`ok` / `err` / `is_ok` / `is_err` / `unwrap` / `map` / `and_then` / `or_else` / ...
- `Sink<Item>`：`std/core/sink.mud`（`io.Stream` 在 `std/core/io.mud` 内直接实现 `Sink<str>`）
- `Source<Item>`：`std/core/source.mud`
- `Flow<Ctx, E>` / `PureFlow<Ctx>`：`std/core/flow.mud`
- `wire<T>`（`Wire<T>`）：`std/core/wire.mud`
- 日常工具：`std/core/path.mud`、`std/core/cli.mud`、`std/core/json.mud`、`std/core/bytes.mud`（紧凑 1B/元素二进制缓冲、LE/BE 大小端读写、`to_hex`/`from_hex`）
- `gc`：`enable` / `limit` / `collect` / `on` / `live` / `count`
