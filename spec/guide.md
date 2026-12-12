# nblang 上手指南

规范在 `00`–`08`，`03` 讲项目组织，这份是"我想干什么，怎么写"。按需要跳着看。

---

## 0. 三分钟

```nblang
let io = import("std/core/io");
let say = io.say;              ;; 一行别名，之后当函数用

let main = lmb () {
  say("hello")
};

export main;
```

- **入口是 `main`，不是文件。** 每个 `.mud` 地位相同；编译器在可达模块里找唯一导出 `main` 的那个，等所有模块初始化完之后调它。
- 模块的顶层语句是**初始化**，只跑一次，用来建绑定，不要在里面做实事。
- 语言里没有任何"内置函数"。`say` 是 `std/core/io` 导出的普通函数。

```sh
nblc hello.mud -I /usr/local/nblang -o hello
./hello
```

---

## 1. 值

```nblang
42              -7              0x1F
1.5             -2.5e-3
"hello"         "带 \n 转义的\t文本"
null

[1, 2, 3]                      ;; 数组，定长
record[ x: 1, y: "a" ]         ;; 记录，字段集定死
lmb (let n) { n * 2 }          ;; 函数值
```

语言只有这七样。`vec`、`map`、`std` 全是库。

**所有复合值都是引用**：`let b = a;` 之后 `b` 和 `a` 是同一个数组/记录，改一个两个都变。

## 2. 绑定

```nblang
let limit = 100;      ;; 只读，lint = 200 会 panic
var i = 0;            ;; 可写
i = i + 1;            ;; 赋值是语句，没有 +=、没有 ++

let p = record[ x: 1 ];
p.x = 5;              ;; 合法：let 只冻结绑定，不冻结内容
p = record[ x: 2 ];   ;; panic: immutable: p
```

**引入名字只有两条路：`let` 和 `var`。** 参数、`for` 变量都必须在名字前写出其中之一；`match` 的模式不引入任何名字。

**右侧可以引用自己**，所以递归直接写：

```nblang
let fact = lmb (let n) { if n < 1 { 1 } else { n * fact(n - 1) } };
```

**同一作用域不能重名**，要遮蔽就开新块：

```nblang
let x = 1;
let x = 2;            ;; 错误：duplicate binding: x

{
  let x = 2;          ;; 合法，新作用域
}
```

## 3. 函数

函数只有一种写法：`lmb`，命名就是绑到名字上。

```nblang
let add  = lmb (let a, let b) { a + b };
let noop = lmb () { };                        ;; 返回 null

add(1, 2)                                     ;; 3
add(1, 2) * 3                                 ;; 调用是后缀，能接着算
```

参数可写 `var`，函数体里就能改它：

```nblang
let countdown = lmb (var n) {
  while n > 0 { n = n - 1 }
  n
};
```

- **块的值 = 最后一个不带分号的表达式**。带分号就是"算完扔掉"。
- 想中途返回，用 `return`：

```nblang
let classify = lmb (let n) {
  if n < 0 { return "负数" }
  if n == 0 { return "零" }
  "正数"                                      ;; 这就是返回值
};
```

- 没有重载、没有尾调用优化。深递归会撞爆栈（SIGSEGV，不是 panic）。

**闭包捕获是引用**：

```nblang
let make = lmb () {
  var n = 0;
  lmb () { n = n + 1; n }
};
let c = make();
c(); c();                                     ;; 1, 2
```

循环里建的闭包看到的是变量最终值。要固定就每轮开个块：

```nblang
let vec = import("std/core/vec");
let fs = vec.new();
for let v in [1, 2, 3] {
  {
    let j = v;                                ;; 每轮一个新的 j
    vec.push(fs, lmb () { j })
  }
}
vec.get(fs, 0)(); vec.get(fs, 1)();           ;; 1, 2
```

## 4. 控制流

```nblang
if n < 0 { say("负") } else { say("非负") }

if a { 1 } else if b { 2 } else { 3 }         ;; if 是表达式，有值

var i = 0;
while i < 10 {
  say(i);
  i = i + 1
}

for let v in [10, 20, 30] { say(v) }          ;; 数组逐元素
for let ch in "abc" { say(ch) }               ;; 字符串逐字节，给 int

for let v in xs {
  if v < 0 { continue }
  if v > 100 { break }
  say(v)
}
```

`break` / `continue` 只作用于最近的循环，**没有标签 break**。要跳出两层，把内层包进函数用 `return`：

```nblang
let find = lmb (let xs, let ys) {
  for let a in xs {
    for let b in ys {
      if a == b { return [a, b] }
    }
  }
  null
};
```

## 5. 数组与记录

```nblang
let array = import("std/core/array");

let a = [10, 20, 30];
a[0]                                          ;; 10
a[1] = 99;                                    ;; 可写
array.len(a)                                  ;; 3
array.slice(a, 1, 3)                          ;; [99, 30]，新数组
array.filled(4, 0)                            ;; [0, 0, 0, 0]
```

**数组是定长的**，没有 `push`。要可增长的用库：

```nblang
let vec = import("std/core/vec");
let v = vec.new();
vec.push(v, 1);
vec.get(v, 0); vec.len(v)
```

记录：

```nblang
let p = record[ x: 1, y: 2 ];
p.x                                           ;; 取
p.x = 10;                                     ;; 改已有字段
p.z = 1;                                      ;; panic：字段集定死了，不能加

let map = import("std/core/map");               ;; 动态键用库
```

记录**没有类型身份**：`record[x:1]` 和 `record[u:2]` 都是 `rec`。要区分就加标签字段 `kind:`。

## 6. match

```nblang
let ty = import("std/core/type");

let describe = lmb (let v) {
  match v {
    0                          -> "零",
    "done"                     -> "结束",
    null                       -> "空",
    _ if ty.type_of(v) == "str" -> "字符串",
    _                          -> "其他"
  }
};
```

- 模式只有四种：字面量（int / float / str）、`null`、`_`。**模式不引入名字**。
- 守卫 `if 条件` 里用被匹配的那个变量（`v` 本来就在作用域里）。
- 第一个命中的分支的值就是 `match` 的值；一个都不中给 `null`。
- 所以**永远写一个 `_` 兜底**，哪怕内容是 `io.panic("unreachable")`——那也把"静默给 null"变成了带位置的崩溃。
- NaN 不等于自身，`nan` 作模式永远不命中；抓 NaN 写 `_ if v != v -> …`。

## 7. 字符串

```nblang
let str = import("std/core/string");

str.format("{}: want {} got {}", [what, want, got])
str.join(["a", "b", "c"], "-")                ;; "a-b-c"
str.split("a,b,c", ",")                       ;; ["a","b","c"]
str.find("hello", "ll", 0)                    ;; 2，找不到给 -1
str.slice("hello", 1, 3)                      ;; "el"
str.to_string(42)                             ;; "42"
str.parse_int("42")                           ;; 42
```

- **字符串不可变**，拼接只有两个手段：`format`（模板）和 `join`（数组 + 分隔符）。
- 长度和下标都按**字节**算。中文一个字三字节。
- 拼很长的串用 `vec` 攒起来再 `join`，别一段段接（那是 O(n²)）。

## 8. 读输入

```nblang
let io = import("std/core/io");
let fs = import("std/core/fs");

let src  = fs.read_file("a.mud");             ;; 整个文件，一句话
let line = io.read_line(io.stdin);            ;; 一行，不含换行
let all  = io.read_all(io.stdin);             ;; 剩下全要
let one  = io.read_byte(io.stdin);            ;; 一个字节的码位
let chunk = io.read_fd(io.stdin, 4096);       ;; 至多 4096 字节
```

| 名字 | 返回值 | EOF 表现 |
|---|---|---|
| `fs.read_file(path)` | 整个文件 | 打不开就 panic |
| `io.read_all(fd)` | 全部剩余 | `""` |
| `io.read_line(fd)` | 一行，**不含换行** | `null` |
| `io.read_byte(fd)` | int（0..255） | `null` |
| `io.read_fd(fd, n)` | 至多 n 字节 | `""` |

逐行读的标准写法（`[]` 是定长数组，攒东西要用 `vec`）：

```nblang
let vec = import("std/core/vec");

let read_all_lines = lmb (let fd) {
  let lines = vec.new();
  var line = io.read_line(fd);
  while line != null {
    vec.push(lines, line);
    line = io.read_line(fd)
  }
  vec.to_array(lines)
};
```

## 9. 模块

一个文件一个模块，模块名是字符串。

```nblang
;; lib/vec.mud
let array = import("std/core/array");
let new  = lmb () { record[ data: [], size: 0 ] };
let push = lmb (let v, let x) { … };
export new, push;
```

```nblang
;; main.mud
let vec = import("vec");                      ;; lib/ 是默认搜索路径
let v = vec.new();
vec.push(v, 1)
```

- 模块的值是个记录，`vec.push` 就是取字段再调用。
- 模块内写短名 `push`，外面靠 `vec.push` 限定。**不要写 `vec_push`**。
- 私有就是不写进 `export`。
- `import` 只能写在顶层 `let` 右边，只接受字符串字面量。
- 顶层语句是初始化，只建绑定，不做 IO、不跑长循环。

## 10. 调 C 库

```nblang
;; lib/z.mud
c_header "zlib.h";
c_link "z";

let crc32    = c_bind_func("crc32", [int, str], int);   ;; 返回 uLong，角色是 int
let compress = c_bind_func("compress2", [out_bytes, str, int], bytes);
let o_rdonly = c_bind_value("O_RDONLY", int);
export crc32, compress, o_rdonly;
```

```nblang
let z = import("z");
z.crc32(0, "hello")
z.compress(data, 4096, 6)                     ;; 第 2 个实参是"我要多大缓冲区"
```

| 角色 | 收什么 |
|---|---|
| `int` `float` `str` | 各自的类型，`str` 自动补 NUL |
| `value` | 任意值原样透传 |
| `handle` | C 指针；`NULL` 变成 `null` |
| `handle!` | 同上，但 `NULL` 直接 panic |
| `out_bytes` | 一个 int 作容量，配合返回角色 `bytes` |
| `rest` | 剩余实参打包成数组（必须放最后） |

**返回角色描述的是 C 函数实际返回什么**：`int` 是 `int64_t`，`float` 是 `double`，`str` 是 `const char*`，`handle` 是 `void*`。只有 `value` 走 `NbVal` 通道，那只在绑 runtime 自己的函数时才用——绑 libc / libz 一律用标量角色。返回角色 `status` 表示"0 成功、非 0 panic"。

`c_bind_value` 是**每次读**，不是快照。

runtime 符号（`nb_*`）不是 C 库，绑它们**不写 `c_link`**；编译器无条件链接 `nbrt`。

## 11. 会 panic 的地方（运行期）

| 现象 | 原因 |
|---|---|
| `immutable: x` | 给 `let` 绑的名字赋值 |
| `uninitialized: x` | 读到还没赋值的槽位（含同块内引用后面才声明的名字） |
| `index out of range` | 数组/字符串越界、负下标 |
| `no such field: z` | 给记录加不存在的字段 |
| `not a function` | 调用了不是函数的值 |
| `arity: want 2, got 3` | 实参数不对 |
| `condition must be int` | 条件给了 float/str/null |
| `use is` | 对数组/记录用了 `==` |
| `is needs reference values` | 对 int/str 用了 `is` |
| `div by zero` | 整数除零 |
| `embedded nul` | 传给 C 的 str 里有 `\0` |
| `closed handle` | 已经关过的句柄又用 |

panic 会打印 `panic: 文件:行:列: 消息`，退出码 2。

**编译错误不是 panic**：`unbound: x`（名字没声明）、`duplicate binding: x`（同作用域重名）、`no entry`、`ambiguous entry`、循环 `import`，都在编译期报、退 1，一行 C 都不生成。

## 12. 高频写法

```nblang
;; 一行别名，省掉模块前缀
let say = io.say;
let format = string.format;

;; 提前退出靠 if + return，不要硬套嵌套
let check = lmb (let x) {
  if x == null { return 0 }
  if x < 0 { return 0 }
  x
};

;; 要构建字符串：vec 攒 + join
let buf = vec.new();
vec.push(buf, "a");
vec.push(buf, "b");
string.join(vec.to_array(buf), "")

;; 有名字的多字段临时值就用 record
let pos = record[ line: 1, col: 1 ];
pos.line = pos.line + 1;

;; 判断类型先比 type_of（注意要带模块前缀，它也是 std/core 导出的普通函数）
if ty.type_of(x) == "str" { … }
```

## 13. 别这么写

| 别写 | 因为 |
|---|---|
| 参数写在 `lmb` 里但不带 `let`/`var` | 语言不允许：名字必须由 `let`/`var` 引入 |
| `match` 里写 `n -> …` 想比较变量 | 模式不引入名字也不比较变量，用 `_ if v == n -> …` |
| 用 `+` 拼字符串 | 没有这个运算，只有 `format` / `join` |
| 拿字符串当缓冲区 | 字符串不可变，用 `vec` 或 `out_bytes` |
| 在模块初始化里做 IO | 初始化顺序由依赖图决定，流程不该交给它 |
| 给内建类型起构造名（`array.new()`） | 字面量 `[]` 就是唯一构造 |
| 靠缩进表达块 | 块只由 `{ }` 决定 |
| 在函数里 `import` | 只允许顶层 `let` 右侧 |