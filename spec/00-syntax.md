# nblang 语法规范（冻结 v3.33）

# nblang v4 语法扩展见 `12-v4-static.md`：类型后缀 `<T>`、类型集合、`expr<T>` 转换与 `lmb` 三括号任意顺序。


## 0. 源文件

- 编码 UTF-8，按**字节**处理；字符串长度与索引一律以字节计。
- 扩展名 `.mud`。
- 换行、空格、制表、`\r` 全部等价于空白；缩进无意义。
- 注释 `;;` 到行尾。单独一个 `;` 是语句结束符，不是注释。

## 1. 关键字与符号

**关键字**（小写，不能用作变量名、参数名、字段名）：

```
lmb   let   var   return  break  continue
if    else  while for     in     match   record
and   or    not   is      null
import export
```

`_` 是通配模式，只出现在 `match` 的分支位置，不是合法名字。

**运算符符号**（固定集合，最长匹配）：

```
+  -  *  /  %  &  |  ^  ~  <<  >>  <  <=  >  >=  ==  !=  =
```

**标点**：`( )` `[ ]` `{ }` `,` `;` `.` `:` `->`

**字面量**：

| 种类 | 形式 |
|---|---|
| INT | `[0-9]+` 或 `0x` hex，无后缀 |
| FLOAT | `[0-9]+ '.' [0-9]+`（`[eE]` `[+-]?` `[0-9]+`）?，小数点后必须至少一位 |
| STR | `"…"`，转义仅 `\" \\ \n \t \0 \xNN` |

`-` 的消歧是纯局部判断：**紧跟数字并入字面量，否则是一元或二元减法**。

## 2. 优先级（照 Python，高 → 低）

| 级 | 运算 |
|---|---|
| 1 | 一元 `-` `~` |
| 2 | `*` `/` `%` |
| 3 | `+` `-` |
| 4 | `<<` `>>` |
| 5 | `&` |
| 6 | `^` |
| 7 | `\|` |
| 8 | `<` `<=` `>` `>=` `==` `!=` `in` `not in` `is` `is not` |
| 9 | `not` |
| 10 | `and` |
| 11 | `or` |

**`not` 比 `-` / `~` 低**，这是 Python 的规定，不是笔误：`not 1 == 2` 读作 `not (1 == 2)`，得 1。同理 `not 2 in xs` 读作 `not (2 in xs)`。写 `not a and b` 读作 `(not a) and b`。

赋值 `=` 不是运算符，是语句的一部分，不参与优先级。没有链式比较（`a < b < c` 不存在，写 `a < b and b < c`）。

## 3. 文法

一句话概括：**块、`if`、`while`、`for`、`match`、`lmb`、`record`、数组、调用都是表达式**；只有绑定、返回、跳转、模块声明是语句。

```
program := statement*

statement := expr ';'?
           | let | var | assign | return | break | continue | export

let     := 'let' SYMBOL '=' expr ';'
var     := 'var' SYMBOL '=' expr ';'
assign  := lvalue '=' expr ';'
lvalue  := SYMBOL ( '.' SYMBOL | '[' expr ']' )+       ;; 至少一个后缀，不得以调用结尾
param   := ( 'let' | 'var' ) SYMBOL
for     := 'for' ( 'let' | 'var' ) SYMBOL 'in' expr block
return  := 'return' expr? ';'
break   := 'break' ';'
continue:= 'continue' ';'
export  := 'export' SYMBOL ( ',' SYMBOL )* ','? ';'

block   := '{' statement* '}'

expr    := binary
         | 'if' expr block ( 'else' ( block | expr ) )?
         | 'while' expr block
         | 'for' ( 'let' | 'var' ) SYMBOL 'in' expr block
         | 'match' expr '{' arm* '}'
         | 'import' '(' STR ')'                    ;; 模块记录，仅限顶层 let 右侧
         | 'lmb' '(' param* ')' block
         | 'record' '[' pairs? ']'
         | '[' elements? ']'
         | block
         | 'null' | INT | FLOAT | STR | SYMBOL | '(' expr ')'
         | expr '[' expr ']'                       ;; 索引
         | expr '.' SYMBOL                         ;; 成员
         | expr '(' arguments? ')'                 ;; 调用，可作用于任意表达式

arm     := pattern ( 'if' expr )? '->' expr ','?
pattern := INT | FLOAT | STR | 'null' | '_'
```

- `if` 的条件是表达式，**不加括号**：`if n < 2 { … }`。因为 `{` 只表示块、`[` 只表示数据，单独的 `{` 永远是块的开始，没有歧义。
- `binary` / `unary` 的具体层级由 §2 的优先级表定义，这里不重复。注意 `not` 虽然是一元前缀，但**优先级在比较之下**（`not a == b` 读作 `not (a == b)`）。
- **括号的角色固定**：`{ }` 恒为代码块，`[ ]` 恒为数据字面量或索引，`( )` 恒为调用实参与分组。前缀 `record` 只用来分辨记录与数组，不参与"代码还是数据"的判断。
- `else` 后面必须跟块或另一个 `if`，因此 `else if c { … }` 就是链式条件，不需要额外语法。
- **`match` 的模式不引入任何名字。** 只有字面量、`null`、`_` 三种，所以没有"裸名字是绑定还是比较"这个问题。需要引用被匹配的值就直接用它所在的变量，需要新名字就先 `let`。
- 分支可带守卫：`pattern if 条件 -> 表达式`，模式命中且守卫为真才选中。
- `record` 的字段名是裸 `SYMBOL`，后面接 `:`，不是表达式。
- 数组、`match` 分支、`record` 字段的末尾逗号都可不写。
- 调用、索引、成员都是**后缀**，绑定最紧、左结合：`a[0].x(1)` 读作 `((a[0]).x)(1)`。任何表达式都能被调用，所以 `p.handler(1)` 和 `(lmb () { 7 })()` 都合法。

## 4. 一切皆表达式

| 表达式 | 值 |
|---|---|
| 块 `{ … }` | **最后一个不带 `;` 的语句的值**；块空或最后一条带 `;` → `null` |
| `if c { a } else { b }` | 被选中分支的值；无 `else` 且条件为假 → `null` |
| `while` / `for` | 恒为 `null` |
| `match` | 命中分支的值；无命中 → `null` |
| `lmb (let p, …) { … }` | 闭包值 |
| `record[ … ]` / `[ … ]` | 新记录 / 新数组 |
| 语句位置的 `expr ';'` | 值被丢弃 |

```nblang
let x = { let y = 3; y };        ;; x 是 3
let z = { let y = 3; y; };       ;; z 是 null，注意那个分号
```

这个区别是 Rust 的规矩，也是这套设计的**唯一一个容易踩的地方**：尾表达式的分号决定它是"值"还是"垃圾"。

## 5. 绑定与可变性

| 形式 | 可变性 |
|---|---|
| `let x = e;` | **只读**。`x = …` 打到只读位 → panic `immutable: x` |
| `var x = e;` | 传统变量，可写 |
| `for let v in arr { … }` | `v` 每轮新建，只读 |
| `for var v in arr { … }` | `v` 每轮新建，可写（改动不影响原数组） |
| 函数参数 `let p` | 每次调用新建，只读 |
| 函数参数 `var p` | 每次调用新建，可写 |

- 可变性由运行时给绑定打一个只读位实现，**不需要静态分析**，闭包捕获后依然生效。
- 赋值写作 `x = e;`，是语句，不是表达式，所以 `a = b = c` 不存在。
- **赋值目标只有三种**：`x`（名字）、`p.f`（字段）、`a[i]`（下标）。链从名字出发，**不得以调用结尾**——`f().x = 1` 不合法。`let` 只冻结名字，所以 `let p = record[…]` 之后 `p.x = 5` 合法、`p = …` 非法。
- **同一作用域内重复绑定同名是错误**（`duplicate binding: x`）。要遮蔽就开新块。
- `let` / `var` 的槽位**先建立、后求值右侧**，因此右侧可以引用自己。只在求值完成前读到它才是 `uninitialized: x`。
- **绑定有固定类型**：类型由初始化式推断（`11-types.md`）。`let` 只读；`var` 是可写绑定，赋值必须保持类型一致——`var x = 1; x = "s";` 是类型错误，`var x = 1; x = 2;` 合法。

## 6. 函数

函数只有一种产生方式：`lmb`。命名函数就是把它绑定到名字上。

```nblang
let fib = lmb (let n) {
  if n < 2 { n } else { fib(n - 1) + fib(n - 2) }
};

let twice = lmb (let f) { f(); f() };
twice(lmb () { io.say("hi") });
```

三种形式，各自只有一个职责，互不重叠：

| 形式 | 唯一职责 |
|---|---|
| `let x = e;` | 绑定一个**只读**名字 |
| `var x = e;` | 绑定一个**可写**名字 |
| `lmb (let p…) { … }` | 产生一个**函数值** |

- **递归**：`let` 的槽位先建立、后求值右侧，所以 `fib` 的右侧可以引用 `fib`。求值完成前读到它才是 `uninitialized: fib`。
- **相互递归**：能写，不需要占位。名字解析在**运行期**，`lmb` 的函数体在**调用时**才查名字，那时另一个函数早已绑好。

```nblang
let even = lmb (let n) { if n == 0 { 1 } else { odd(n - 1) } };
let odd  = lmb (let n) { if n == 0 { 0 } else { even(n - 1) } };
io.say(even(10));     ;; 合法
```

代价只有一条：`let f = lmb (let x) {` 比 `let f(x) = {` 多出的字符，"这是函数"的记号离名字远一点。换来的是没有糖、没有例外、没有第二种写法。

**`var f = lmb …` 也合法**——那就是一个可写的函数值变量，允许被重新赋值。不想让它被改，就用 `let`。函数值的类型是推断出的箭头类型 `(T₁, …, Tₙ) -> R`：参数类型由函数体内用法推断、返回类型由块尾值/`return` 推断（`11-types.md` §3）；`var f` 换绑时必须换到类型兼容的函数。

## 7. 记录与数组

```nblang
let p = record[ x: 1, y: 2 ];
io.say(p.x + p.y);

let a = [1, 2, 3];
io.say(a[0]);
a[1] = 99;                        ;; 数组元素可写，不受 let 限制
```

**`let` 只冻结绑定，不冻结内容**：`let p = record[…]` 之后 `p.x = 5` 合法，`p = record[…]` 非法。要深冻结得靠约定，语言不管——这条写死，避免"不可变"这个词被误解。

记录的类型是**结构形状**（字段名 → 类型的有序表），没有名义身份；动态键用 `std/core/map`（`11-types.md` §5）。

一个副作用值得知道：`[x]` 是装着一个元素的数组，`[x: 1]` 是记录，**只差一个冒号**。所以记录必须带 `record` 前缀，不许写成裸 `[x: 1]`——否则手滑就是两个类型，编译器也没法替你发现。

## 8. 唯一的写法

| 语义 | 唯一形式 | 不存在的形式 |
|---|---|---|
| 绑定 | `let x = 3;` / `var x = 3;` | `x := 3`、`$x` |
| 赋值 | `x = 3;`（名字） / `p.x = 3;`（字段） / `a[i] = 3;`（下标） | `x += 1`、`x++`、`f().x = 1` |
| 命名函数 | `let f = lmb (let x) { … };` | `func f(…)`、`let f(x) = …` |
| 匿名函数 | `lmb (let x) { … }` | `lambda`、`\x ->` |
| 条件 | `if c { a } else { b }` | 三元 `?:`、`when` |
| 循环 | `while c { … }` / `for let v in a { … }` | `loop`、`do…while` |
| 分支 | `match v { p -> e, … }` | `switch`、`cond` |
| 记录 | `record[ x: 1 ]`，取 `p.x` | `{"x": 1}`、`p["x"]`、裸 `[x: 1]` |
| 数组 | `[1, 2, 3]`，取 `a[0]` | `array(1, 2, 3)` |
| 值相等 | `==` `!=` | `equals`、`eq` |
| 同一性 | `is` `is not` | `===`、`ptr_eq` |
| 逻辑 | `and` `or` `not` | `&&` `\|\|` `!` |
| 注释 | `;;` | `#`、`//`、`/* */` |

## 9. 消息输出

- 有位置：`<file>:<line>:<col>: <level>: <msg>`
- 无位置：`<prog>: <level>: <msg>`
- `<file>` 是**模块名**，不是路径（见 `04` §1）；`<prog>` 是程序名 `nblc`
- `<level>` 仅四种：`error` `warning` `note` `debug`
- 消息正文小写、不以句号结尾、不折行
- 全部写 stderr；编译产物写 stdout
- 着色：仅当目标流是终端、且未设置 `NO_COLOR`
- 退出前若 error/warning 计数非零，追加一行：`<prog>: 2 errors, 1 warning`

**错误消息文本属于规范的一部分**：测试基线比对 stderr 原文。

## 10. 位置信息

- 行号、列号均从 1 起。
- 列以**字节**计：语言只能按字节访问字符串，算不出字符列号。含中文的源码列号有偏差，接受。
- 每个 token、每个 AST 节点都携带位置。

## 11. 示例

```nblang
;; fib.mud
let io = import("std/core/io");
let say = io.say;                     ;; 一行别名，省得每次写 io.say

let fib = lmb (let n) {
  if n < 2 { n } else { fib(n - 1) + fib(n - 2) }
};

let main = lmb () {
  var i = 0;
  while i < 5 {
    say(fib(i));
    i = i + 1;
  }

  let xs = [1, 2, 3];
  for let v in xs { say(v * 2) }

  let p = record[ x: 1, y: 2 ];
  say(p.x + p.y);

  let twice = lmb (let f) { f(); f() };
  twice(lmb () { say("hi") });

  if 2 in xs and not 5 in xs {
    say(describe(xs))
  }
};

let describe = lmb (let v) {
  match v {
    0     -> "zero",
    null  -> "nothing",
    _     -> "别的",
  }
};

export fib, main, describe;
```

另一个文件：

```nblang
;; vec.mud — 库，不是原语：定长数组 + 一个长度字段
let new  = lmb () { record[ data: [], size: 0 ] };
let push = lmb (let v, let x) { … };   ;; 需要时用 filled() 扩容再复制
let get  = lmb (let v, let i) { v.data[i] };
let len  = lmb (let v) { v.size };
export new, push, get, len;
```

```nblang
;; main.mud
let vec = import("vec");
let xs = vec.new();
vec.push(xs, 1);
say(vec.get(xs, 0));
```