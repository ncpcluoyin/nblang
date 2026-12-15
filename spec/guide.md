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
let limit = 100;      ;; 只读，limit = 200 会 panic
var i = 0;            ;; 可写；类型固定为 int（var i = 0; i = "s" 是类型错误）
i = i + 1;            ;; 赋值是语句，没有 +=、没有 ++

let p = record[ x: 1 ];
p.x = 5;              ;; 合法：let 只冻结绑定，不冻结内容
p = record[ x: 2 ];   ;; panic: immutable: p

let a = [1, 2, 3];
a[1] = 99;            ;; 合法：数组元素可写，不受 let 限制
```

**赋值目标只有三种**：名字 `x`、字段 `p.f`、下标 `a[i]`。链必须从名字出发，`f().x = 1` 不合法——调用之后不能再赋值。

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
array.grow(a, 5)                              ;; [99, 30, null, null, null]
```

`array.grow(a, n)` 返回一个长度 `n` 的**新数组**：前 `len(a)` 个元素照抄，其余是 `null`。`n` 小于现长度是 panic。它是"复制到更大数组"的唯一手段——**但实现会在可能时原地延长**（数组正好在 arena 顶端时），所以顺序构建时几乎不花内存。

**数组是定长的**，没有 `push`。要可增长的用库：

```nblang
let vec = import("std/core/vec");
let v = vec.new();
vec.push(v, 1);
vec.get(v, 0); vec.len(v);

vec.reserve(v, 10000);                        ;; 知道规模就先要够，之后 push 不再分配
vec.to_array(v)                               ;; 截到当前长度的普通数组
```

`vec` 内部是分块存的：每块 32 格，满了才追加一块，扩容时复制的是块指针而不是元素。所以 `push` 一万次留下的垃圾是几百字节，不是几兆。代价是 `get` 做两次下标——可以忽略。

**别去读 `v.blocks` / `v.size`。** 那是内部字段，虽然名字写在规范里（因为 `keys` 会看到），但直接把它们当 API 用，等于把 vec 的实现钉死。

记录：

```nblang
let p = record[ x: 1, y: 2 ];
p.x                                           ;; 取
p.x = 10;                                     ;; 改已有字段
p.z = 1;                                      ;; panic：字段集定死了，不能加

let map = import("std/core/map");               ;; 动态键用库
```

记录**没有名义类型身份**，类型是字段名 → 类型的**结构形状**。要区分就加标签字段 `kind:`；动态键用 `map`。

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

### 取一个字节

语言里**没有"字符"这一级**：只有 int（0..255）和 str（字节串）。

| 需要什么 | 写法 | 结果 |
|---|---|---|
| 第 `i` 个字节的码位 | `s[i]` 或 `array.at(s, i)` | **int** |
| 第 `i` 个字节构成的 1 字节串 | `str.slice(s, i, i + 1)` | **str** |
| 单字节串换成码位 | `str.character_code(c)` | int |
| 码位造 1 字节串 | `str.character(n)` | str |
| 遍历所有字节 | `for let b in s { … }` | 每轮 **int** |
| 字节数 | `array.len(s)` | int |

**`s[i]` 给的是 int，不是 str。** 这一点最容易写错：

```nblang
s[0] == "a"        ;; 永远为 0：int 与 str 比较按规范返回 0，不 panic
s[0] == 97         ;; 这样才对
```

`slice` 是半开区间，`slice(s, 1, 1)` 是空串。

判字节的常用写法：

```nblang
let is_digit = lmb (let b) { b >= 48 and b <= 57 };
let is_alpha = lmb (let b) {
  (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
};
```

**没有 Unicode 解码。** `len("汉")` 是 3，`"汉"[0]` 是 230。要按码位处理得自己在库里解 UTF-8。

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
z.compress(data, 4096, 6)                     ;; 第 1 个实参是"我要多大缓冲区"
```

### 参数角色

| 角色 | C 侧 | 用于 |
|---|---|---|
| `int` `float` | `int64_t` `double` | 数字 |
| `str` | `const char*, size_t` | 认长度的 API：`write`、`compress2` |
| `cstr` | `const char*` | 只认 NUL 的 API：路径、格式串、`fopen` |
| `handle` | `void*`；`null` 传 `NULL` | 任何指针 |
| `out_bytes` | `char*, size_t*` | 容量走**指针**、长度写回指针的 API |
| `out_buf` | `char*, size_t` | 容量走**值**、长度靠返回值报的 API（`strftime`） |
| `int_ptr` `float_ptr` | `int64_t*` `double*` | 传 `const time_t*` 这类只读指针 |
| `value` | `NbVal` | 只在绑 runtime 自己函数时用 |
| `rest` | 剩余实参打包成数组 | 必须放最后，只给 runtime 用 |

`str` 和 `cstr` 选错，`cc` 会报 `too many arguments`——编译期就暴露，不会拖到运行期。

### 返回角色

`int` `float` `str` `handle` `handle!` `status` `bytes` `none` `value`。

- 标量角色描述的是 **C 函数实际返回什么**：`int` 是 `int64_t`，`float` 是 `double`，`str` 是 `const char*`，`handle` 是 `void*`。
- 只有 `value` 走 `NbVal` 通道，那只在绑 runtime 自己的函数时才用——绑 libc / libz 一律用标量角色。
- `status` 是"0 成功、非 0 panic"。
- `bytes` 取缓冲区的有效长度：有 `out_bytes` 就用它写回的，只有 `out_buf` 就用返回值。

### 结构体怎么办

语言没有结构体类型，一切聚合都通过 `handle` **间接**操作。偏移量不用你算——类型名原样拼进生成的 C，由 `cc` 算：

```nblang
c_header "time.h";

let localtime = c_bind_func("localtime", [int_ptr], handle);   ;; struct tm*
let tm_year   = c_bind_field("struct tm", "tm_year", int);     ;; 读字段
let tm_set_mon = c_bind_field_set("struct tm", "tm_mon", int); ;; 写字段
let tm_alloc  = c_bind_alloc("struct tm");                     ;; arena 里分配 sizeof

let stat_call = c_bind_func("stat", [cstr, handle], status);   ;; 路径只认 NUL
```

```nblang
let tm = localtime(time(null));
io.say(tm_year(tm) + 1900);

let t = tm_alloc();
tm_set_mon(t, 11);
```

- `c_bind_field(T, 字段, 角色)` → `handle → 值`；`_set` 版本是 `(handle, 值) → null`。
- `c_bind_deref(T, 角色)` / `c_bind_deref_set` 用于"指针指向的标量"。
- `c_bind_alloc(T)` 每次求值都新分配一块，内容清零。
- 类型名必须被某个 `c_header` 完整声明过。拼错的后果是 `cc` 编译期报错。

**两个坑**：`localtime` / `gmtime` 返回的指针指向 libc 静态区，下一次调用就覆盖；`mktime` 会写回它收到的 `struct tm`。要留住数据就立刻读出字段，或者用 `tm_alloc` 自己拼一份。

### 几条规矩

- `c_bind_value` 是**每次读**，不是快照。宏和全局变量都能用。
- `c_bind_*` 是普通表达式，**任何模块、任何位置都能写**；把 FFI 收在单独模块里只是习惯，不是规定。
- runtime 符号（`nb_*`）不是 C 库：绑它们**不写 `c_link`，也不写 `c_header`**，编译器无条件链接 `nbrt` 并嵌入声明块。
- 不支持：结构体按值、`union`、位域、变参 C 函数、函数指针、单精度。
- 手写 C shim 是禁止的——加一个 C 库只写一个 `.mud`。

## 11. 会 panic 的地方（运行期）

| 现象 | 原因 |
|---|---|
| `immutable: x` | 给 `let` 绑的名字赋值 |
| `uninitialized: x` | 读到还没赋值的槽位（含同块内引用后面才声明的名字） |
| `index out of range` | 数组/字符串越界、负下标 |
| `slice: out of range` | `slice` 的区间不合法（`from < 0`、`to < from`、`to > 长度`） |
| `no such field: z` | 给记录加不存在的字段 |
| `not a function` | 调用了不是函数的值 |
| `arity: want 2, got 3` | 实参数不对 |
| `condition must be int` | 条件给了 float/str/null |
| `use is` | 对数组/记录用了 `==` |
| `is needs reference values` | 对 int/str 用了 `is` |
| `div by zero` | 整数除零 |
| `embedded nul` | 传给 C 的 str 里有 `\0` |
| `closed handle` | 已经关过的句柄又用 |
| `null handle` | 需要指针的地方拿到了 `null` |
| `null str` | C 返回了 `NULL`，而角色是 `str` |
| `vec: index out of range` | 库层的消息，`vec.get` / `vec.set` 越界 |
| `vec: pop from empty` | 对空 vec 做 `pop` |

**库层 panic 一律 `<模块名>: <说明>`**，文案登记在该模块的规范条目里，测试同样逐字比对。所以看到 `vec:` 开头就知道是 `std/core/vec` 报的，不用猜。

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

;; 要可变缓冲区、要让 C 填东西：交给 arena，别自己管内存
let info = stat_alloc();
stat_call(path, info)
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
| `s[0] == "a"` | `s[0]` 是 int；与 str 比较恒为 0。写 `s[0] == 97` |
| 绑 C 路径时用 `str` 角色 | 只认 NUL 的 API 要 `cstr`，否则 C 侧实参个数不对 |
| 手写 C 包装函数 | 绑定是声明；加一个库只写一个 `.mud` |
| `f().x = 1` | 赋值目标只能是"从名字出发的 `.` / `[]` 链"，调用之后不能再赋值 |
| 直接读 `v.blocks` / `v.size` | 那是 `vec` 的内部字段；用 `vec.get` / `vec.len` |