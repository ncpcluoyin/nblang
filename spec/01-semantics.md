# nblang 语义规范（冻结 v3.35）

## 1. 执行模型

**没有"主文件"。** 每个 `.mud` 是等价的模块，各自有一份**模块初始化**：它的顶层语句。该模块首次被 `import` 时执行一次，依赖在前。

启动流程：

1. 从命令行指定的模块出发，按依赖顺序初始化所有可达模块，每个模块一次；
2. 初始化全部完成后，以 **0 个实参**调用**入口模块的 `main`**；
3. `main` 的返回值忽略；若它需要实参，是运行期 panic `arity: want <N>, got 0`（静态看不出一个值的元数，见 `08` §2.1）。退出码由 `exit` 或正常结束决定。

入口模块 = **可达模块中唯一导出 `main` 的那个**。零个或多于一个都是编译错误。

```nblang
;; 任何想被直接运行的文件都要有这两行
let main = lmb () { … };
export main;
```

**所有文件同一优先级**，编译器需要的只是"从哪开始"，这个约定就是"谁导出了 `main`"。

其余规则：

- 块、`if`、`while`、`for`、`match`、`lmb`、`record`、数组、调用、`c_bind_*` **全部是表达式**，都有值。
- 语句位置的表达式，其值被丢弃。**没有隐式返回**：`lmb` 的值来自块的值或 `return`。
- 求值顺序：**从左到右，严格固定**。短路见 §5，那是唯一的例外。
- 语句以 `;` 结束；块的值取其最后一条**不带 `;`** 的语句。

## 2. 值

| 类型 | 说明 | tag |
|---|---|---|
| `int` | 64 位有符号 | 0 |
| `str` | 不可变字节串 | 1 |
| `arr` | 可变数组 | 2 |
| `rec` | 字段集在构造时固定的字符串键记录；无类型身份 | 3 |
| `function` | 闭包：code + env | 4 |
| `null` | 空 | 5 |
| `handle` | 不透明 C 指针 | 6 |
| `float` | IEEE 754 binary64 | 7 |

类型由推断得到（`11-types.md`）：绑定有固定类型、`lmb` 有箭头类型；**静态已知**的类型不符是编译错误，推断不出的值（`?` / `lmb`）保留运行期 panic。`rec` 是结构形状（字段名 → 类型），没有名义身份。

```c
typedef struct { int tag; union { long i; double f; void *p; } u; } NbVal;   /* 16 字节 */
```

`function` 值指向一对 `{ code, env }`，见 §4。

## 3. 作用域、槽位与闭包

### 3.1 槽位

- 一个**槽位** = 一个值 + 一个只读位。
- **作用域** = 槽位的有序表。块 `{}` 开一张新表，父指针指向上层。
- 槽位号由编译器按块内 `let` / `var` 的出现顺序分配。
- **名字解析在编译期完成**：`Sym` 解析成 `(层数, 槽位号)`，运行期没有任何名字查找。找不到同名槽位是**编译错误** `unbound: x`，不是 panic。
- **`c_bind_value` 产生的绑定不占槽位。** 它是"惰性绑定"：每次求值这个名字都重新读一次 C 符号（`07` §4），不存值。所以 `let e = c_bind_value("errno", int);` 之后每次用到 `e` 都是一次新的读取。
  - 若这种绑定被 `export`，模块记录里存的是**初始化时读到的那一个值**——模块记录是静态值，跨模块拿到的是快照，不是每次重读。这条是实现决定的边界，写出来免得两边各猜。
  - 模块记录是**不可变快照**：对模块记录（包括它的别名）赋字段在运行期 panic `immutable: module record`（v3.48；普通 `rec` 字段仍可写）。这让 `m.f(...)` 在编译期直调导出绑定成为可能，见 `09` §5.11。

理由：运行期查名字要维护"名字 → 槽"的表，且每次访问都要走链；编译期算好是零开销，拼错名字也能当场报出来。代价见 §3.4。

### 3.2 产生绑定

| 形式 | 只读位 | 可见范围 |
|---|---|---|
| `let x = e;` | 只读 | 从该槽位建立起，到本块结束 |
| `var x = e;` | 可写 | 同上 |
| `lmb (let p, var q) { … }` 的 `let p` / `var q` | 各自声明 | 函数体 |
| `for let v in e { … }` / `for var v in e { … }` | 各自声明 | 每轮新建 |
| `import("m")` 引入到模块作用域的名字 | 随模块 | 模块顶层 |

**引入名字只有两条路：`let` 与 `var`。** 参数、`for` 变量都必须在名字前写出其中之一，没有隐式绑定；`match` 的模式**不引入任何名字**。这条是硬规则，不在任何位置开例外。

- **`let` / `var` 的槽位先建立、后求值右侧**，因此右侧可以引用自己；求值完成前读到它才是 `uninitialized: x`。
- **同一作用域内重复绑定同名是错误**（`duplicate binding: x`）。要遮蔽就开新块。
- 赋值写作 `x = e;`，是语句。三种目标各有各的检查：
  - `x = e` → `x` 在编译期已解析到槽位，只读槽 → panic `immutable: x`
  - `p.f = e` → 等价于 `set_field`；键不存在 → panic `no such field: f`
  - `a[i] = e` → 等价于 `set_at`；越界 → panic `index out of range`
- **绑定有固定类型**（由初始化式推断，`11-types.md` §2）：`var x = 1; x = "s";` 是类型错误；赋值必须类型一致。只读位仍是运行时的（给 `let` 赋值照旧是运行期 panic `immutable: x`）。

### 3.3 闭包

- `lmb (p…) block` 求值时：**不执行 body**，只把 code 与当前作用域链的指针打包成一个值。
- 调用时：新建帧，放参数，帧的父指针指向闭包记的那条链，然后在帧内执行 body。
- **捕获是引用，不是值。** 循环里建的闭包看到变量的最终值。
- `let` 的只读位跟着槽位走，闭包里依然生效。
- 函数名就是普通名字。没有独立的函数命名空间，没有重载。
- `lmb` 表达式的类型是推断出的箭头类型 `(T₁, …, Tₙ) -> R`：参数类型由函数体内的用法推断，返回类型由块尾值 / `return` 推断（`11-types.md` §3）。

### 3.4 递归

- `let f = lmb (let n) { … f(n - 1) … };` 成立，因为槽位先于右侧求值建立。
- 相互递归也成立，不需要占位。

**代价：一个块里的绑定名在处理该块语句之前全部收集。** 所以同一块内引用**后面**才声明的名字，不是 `unbound`，而是槽位已存在、值时还没写 → panic `uninitialized: x`。跨块没有这个问题：引用外层后面才声明的名字仍是编译错误 `unbound`，因为外层块的名字在进入内层块时已全部可见。

## 4. 求值规则

### 4.1 后缀与二元

- 调用 `e(args)`、索引 `e[i]`、成员 `e.name` 都是后缀，绑定最紧、左结合：`a[0].x(1)` 读作 `((a[0]).x)(1)`。
- 任何表达式都能被调用；取到的值 tag 不是 `function` → `not a function`；实参数 ≠ 形参数 → `arity: want N, got M`。
- 二元运算符按 `00-syntax.md` §2 的优先级结合。

### 4.2 控制流

| 形式 | 求值 |
|---|---|
| `if c { a } else { b }` | `c` 必须是 `int`（否则 `condition must be int`）；0 走 `else`。无 `else` 且为假 → `null` |
| `while c { … }` | `c` **每轮重新求值**；恒返回 `null` |
| `for let v in e { … }` `for var v in e { … }` | `e` 求值一次：`arr` 逐元素、`str` 逐字节（给 `int`）；其它类型 panic。每轮新建 `v`，可变性按 `let`/`var`；恒返回 `null` |
| `match e { … }` | 见 §4.3 |

`break` / `continue` 穿透 `block`，作用于最近的 `while` / `for`。

### 4.3 `match`

模式按书写顺序尝试，第一个匹配的分支求值，其结果就是 `match` 的值：

| 模式 | 匹配条件 |
|---|---|
| INT | 值是 `int` 且相等 |
| FLOAT | 值是 `float` 且相等 |
| STR | 值是 `str` 且字节相等 |
| `null` | 值是 `null` |
| `_` | 永远匹配，不绑定 |

**模式匹配不做类型转换、也不套用 `==` 的越界规则。** 判定只有两步：先看值的类型与模式类型是否一致，一致再比值。因此 `match some_record { null -> … }` 是安全的——类型不符就是不匹配，不会 panic。

因此：`2` 不匹配 `2.0`；`arr` / `rec` / `function` / `handle` 只能被 `_` 命中。

**模式不引入任何名字。** 想引用被匹配的值，就用它所在的变量（`match v { 0 -> … }` 里 `v` 仍可见）；想给它起个新名字，先 `let`。所以不存在"裸名字是绑定还是比较"的歧义。

分支可带**守卫**：`pattern if expr -> body`。模式命中后先求值守卫（必须是 `int`），非 0 才选中该分支，否则继续尝试下一分支。

NaN 不等于自身，所以 `nan` 作模式永远不会命中；抓 NaN 写 `_ if v != v -> …`。

无任何分支匹配 → `null`。`_` 之后还能有模式（守卫可能为假），但那个模式永远只能靠 `_` 之外的守卫命中，属于显然的错误，编译器给 warning。

## 5. 逻辑与包含

| 形式 | 语义 | panic |
|---|---|---|
| `a and b` | `a` 求值；为 0 则结果 0 且**不评估** `b`；否则评估 `b`，结果为 `b != 0` | 任一非 int |
| `a or b` | `a` 求值；非 0 则结果 1 且不评估 `b`；否则评估 `b` | 任一非 int |
| `not a` | `a == 0` 给 1，否则 0 | 非 int |
| `x in xs` / `x not in xs` | `xs` 必须是 `arr`；用 `==` 逐个比 | `xs` 非 arr |

不存在的真值：只有 `int` 0/1。`float`、`str`、`null` 都不能作条件，也不能参与逻辑运算。

## 6. 相等与比较

| 形式 | 允许的操作数 | 语义 |
|---|---|---|
| `==` `!=` | 都是数值（int/float）、都是 `str`、都是 `null` | 数值按值提升比较；str 按字节；null 只等 null |
| `==` `!=` | 任一侧是 `arr` / `rec` / `function` / `handle` | **panic**：`use is` |
| `==` `!=` | 其它混搭（如 int 对 str） | 返回 0，不 panic |
| `is` `is not` | 两侧都是 `arr` / `rec` / `function` / `handle` / `null` | 指针或单例比较 |
| `is` `is not` | 任一侧是 `int` / `float` / `str` | **panic**：`is needs reference values` |
| `<` `<=` `>` `>=` | 都是数值，或都是 `str` | 数值提升比较；str 字节字典序 |
| `<` 等 | 其它 | panic |

**NaN**：`==` 遵循 IEEE，`nan == nan` 是 0、`nan != nan` 是 1、`nan < x` 也是 0。写死。

## 7. 数值语义

### 7.1 整数

- 溢出**回绕**（二补数）。
- `/` 向零截断；`%` 余数符号随被除数；除数为 0 → panic。
- `>>` 算术右移；`<<` `>>` 的移位量取 `count & 63`。
- 字面量须在 `[-2^63, 2^63-1]` 内，**十六进制同样受限**：`0xFFFFFFFFFFFFFFFF` 是编译错误。语言没有无符号类型，让十六进制写出负数会引入"同一个值两种写法"。要位模式层面的全 1，写 `-1`。

### 7.2 浮点

- 完全遵循 IEEE，不 panic：`1.0 / 0.0` 得 `+∞`，`0.0 / 0.0` 得 NaN。
- **但浮点字面量超出 binary64 的范围是编译错误**（`float literal out of range`），和整数越界一样。`let x = 1.0e999;` 不能编译——否则 `-ast` 要打印 `inf.0` 这种怪东西，生成的 C 里 `inf` 也会让 `cc` 报错。计算产生的 `±∞` 与 NaN 不受影响。

### 7.3 混合与转换

| 运算 | 规则 |
|---|---|
| `+` `-` `*` `/` | 两侧都是 int → 整数运算；任一 float → 另一个提升，结果 float |
| `%` `&` `\|` `^` `~` `<<` `>>` | **仅 int**；出现 float → panic |
| 一元 `-` | 保持类型 |
| 比较与 `==` | 见 §6，数值之间允许提升 |

int → float 只在 `|x| ≤ 2^53` 时精确。float → int 需显式 `to_int`：向零截断，NaN / `±∞` / 越界 → panic。

## 8. 编译期检查

报错，退出码 1：

- 裸原子作语句（语句要么是 `expr ';'`，要么是绑定/返回/跳转/模块声明）
- `let` / `var` 的目标不是 `SYMBOL`
- 同一作用域重复绑定同名
- 保留字被用作名字
- `break` / `continue` 不在任何 `while` / `for` 内；`return` 不在任何 `lmb` 内
- `import` / `export` 不在顶层、模块名不是字符串字面量、模块找不到
- 模块缺少 `export` 或多于一条；`export` 的名字不是本模块顶层绑定
- 导入的名字与当前作用域冲突
- 循环依赖
- `c_header` / `c_link` / `c_bind_*` 的参数形态不对
- 字面量越界
- 类型错误：绑定类型不一致、静态可判定的运算符/内建参数类型不符、函数调用实参类型/元数与箭头类型不符（`11-types.md`；实施状态见 `06-roadmap.md` §3.2）
- 括号、分号、逗号不配对等词法/语法错误

原则：**能静态判定的，一律编译期报错。**

## 9. 运行期 panic

### 9.1 形式

退出码 2，写 stderr，格式：

```
panic: <file>:<line>:<col>: <msg>
```

位置由编译器插桩提供：每个**语句**开头把当前位置写进全局 `nb_here`，panic 时读出来。粒度是语句，不是子表达式——每条子表达式都插桩会让生成代码膨胀一倍，而语句级精度足够定位。

没有位置时退化为 `panic: <msg>`。**`--release` 构建（`09` §6.1）就是这种情况**：它不生成插桩，所以所有 panic 都只有消息主体。

### 9.2 必须自己退出，不得被信号终止

- 直接 `write(2, buf, n)` + `exit_group(231)`。不经 `printf`（有缓冲，末行可能丢），不经 `exit`（会跑清理）。
- panic 期间**禁止分配内存**，消息写入预分配的静态缓冲区。
- 语言层的任何失败都对应退出码 2。**139 / 134 / 136 在正常失败中不应出现**；出现即运行时自身有 bug，或落入 9.3。

### 9.3 不在保证范围内

| 情况 | 信号 | 说明 |
|---|---|---|
| 栈溢出 | SIGSEGV(139) | 无栈深度检查 |
| 悬垂 `handle` | SIGSEGV(139) | C 侧释放了对象，语言侧仍持有，见 `07-ffi.md` |
| 内核 OOM kill | SIGKILL(137) | overcommit 下 `mmap` 常成功 |
| 野指针 | — | 语言无法表达裸指针；`handle` 除外 |

### 9.5 panic 文本表

**消息文本是契约**（`00` §9）：测试逐字节比对 stderr，两份实现必须产出同一句。`<op>` 是引发错误的运算符或函数名，`<type>` 是 `type_of` 的名字。

| 场合 | 文本 |
|---|---|
| 实参个数 | `arity: want <N>, got <M>` |
| **参数类型（通用）** | `<原语名>: want <期望类型>, got <type>`。期望类型取 `02` §3 各条目「参数类型 → 返回」列的左边；多个类型用英文列举式 `<a>, <b> or <c>`（`len` 是 `want str, arr or rec`，`to_float` 是 `want int or float`） |
| `grow` 参数 | `grow: want arr, got <type>` / `grow: want int, got <type>` |
| `grow` 缩容 | `grow: cannot shrink <len> to <n>` |
| `from_bytes` 区间 | `from_bytes: out of range`（`from < 0`、`to < from`、`to > 长度`） |
| `from_bytes` 元素 | `from_bytes: byte out of range`（元素不是 0..255 的 int） |
| 运算符要 int | `<op>: want int, got <type>` |
| 运算符要数值 | `<op>: want int or float, got <type>` |
| FFI 实参角色 | `<who>: want <role>, got <type>` |
| 比较类型混合 | `cannot compare <type> and <type>` |
| `in` 右操作数 | `in: want arr, got <type>` |
| 下标 | `at: want int, got <type>` / `at: want str or arr, got <type>` |
| 越界 | `index out of range`（数组下标、字符串下标、`c_bind` 的槽位号都不会出现这条，用户可见的只有容器访问） |
| `slice` 越界 | `slice: out of range`；实参类型不符另有 `slice: want int, got <type>` / `slice: want str or arr, got <type>` |
| 下标赋值 | `set_at: want arr, got <type>` |
| 取字段 | `<who>: want rec, got <type>` |
| 字段不存在 | `no such field: <键>` |
| `len` | `len: want str, arr or rec, got <type>` |
| `slice` | `slice: want int, got <type>` / `slice: want str or arr, got <type>` |
| `for` 迭代 | `for: cannot iterate <type>` |
| `join` | `join: want arr, got <type>` / `join: want str element, got <type>` |
| 转换 | `to_float: want int or float, got <type>` / `to_int` 同理 |
| 只读 | `immutable: <名字>` |
| 模块记录赋值 | `immutable: module record` |
| 未初始化 | `uninitialized: <名字>` |
| 条件 | `condition must be int` |
| 引用相等 | `use is` |
| 值类型 `is` | `is needs reference values` |
| 除零 | `div by zero` |
| FFI 返回值 | `null str` / `null handle` / `c function <符号> failed: <码>` |
| FFI 传参 | `embedded nul` |
| 句柄失效 | `closed handle` |
| 管道断开 | `broken pipe` |
| arena 耗尽 | `out of memory` |

**消息里的名字一律是语言层的**：写 `grow`，不写 `nb_arr_grow`。用户从没见过 `nb_` 前缀，错误消息里出现它只会让人去找一个不存在的函数。

**例外只有两处，都有明确理由：**

1. **`std/c`**：绑的是别人的符号，`<who>` 就是 `c_bind_func` 第一个实参的字符串（`07` §8.1），写 `compress2` 而不是另编一个名字。
2. **`record` 的 `field` / `set_field` / `has_field`**：键走 C 字符串通道（`const char*, int64_t`），不能改成 `value`，原因见 `09` §5.13。所以这三条消息里会出现 `nb_field` / `nb_set_field` / `nb_has_field`：
   - `nb_field: want str, got <type>`
   - `nb_set_field: want str, got <type>`
   - `nb_has_field: want str, got <type>`

   这条不影响热路径：语法 `p.x` 直接调 runtime，压根不经过绑定，不会产生这类消息。

**不在上表的是编译器内部不变量**（例如 `slot: index out of range`、`rec_key: negative key length`）。它们触发就说明生成的代码或 runtime 有 bug，不承诺给用户看。

**库层消息同样是契约。** `std/core` 里的 nblang 代码自己调 `panic` 时，文案一律以 `<模块名>: ` 开头（小写、不以句号结尾），并登记在该模块的规范条目里——不要在 `01` 这里重复，也不要两边都写。

已登记的库层消息：

| 模块 | 文本 | 出处 |
|---|---|---|
| `vec` | `vec: index out of range` | `02` §3.2.1 |
| `vec` | `vec: pop from empty` | `02` §3.2.1 |

原则和运行时消息一致：**测试逐字节比对 stderr**，两份实现必须产出同一句。加一条库层消息就等于改规范，要连同条目和测试一起改。

### 9.6 SIGPIPE

启动时忽略 `SIGPIPE`。`write` 返回 `-EPIPE` 时 panic `broken pipe`。

## 10. 模块

每个 `.mud` 是模块，有自己的顶层作用域。**模块的值是一个记录**：`export` 列出的名字 → 值。模块初始化在首次被 `import` 时执行一次。

**入口不是文件，是 `main`**：可达模块中唯一导出 `main` 的那个，其 `main` 在全部初始化完成后被调用。零个或多个都是编译错误。

编译分扫描期与解析期两段，依赖图在扫描期确定。完整规则见 `08-modules.md`。

## 11. 内存

- `str` / `arr` / `rec` / `function` 从 **arena** 分配，**永不释放**。无 GC。
- arena 耗尽 → panic `out of memory`。
- 进程退出即全部释放。

## 12. 退出码

| 谁 | 码 | 含义 |
|---|---|---|
| `nblc` | 0 | 成功 |
| `nblc` | 1 | 用户源码有错（编译错误） |
| `nblc` | 2 | **用法错误，或编译器自身的不变量被打破**（`04` §7 的 panic），或请求了尚未实现的模式（`-S`） |
| 生成出的程序 | 0 | 正常结束 |
| 生成出的程序 | 2 | 运行期 panic |

## 13. 明确不在范围内

无符号整数、任意精度数值、GC、异常与错误恢复、尾调用优化、重载、宏、多线程、增量编译。

**没有错误恢复机制**：不存在 `try` / `catch` / 错误返回值，任何失败都是中止。唯一例外是 `file_exists`：可预期的"文件不存在"先用它判断。

**没有栈深度检查**：见 §9.3。