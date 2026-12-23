# nblang — stage0 编译器

nblang 是一门小语言，设计上只有几条硬规则：绑定只有 `let`（只读）与 `var`
（可写）两种；函数只有 `lmb` 一种写法；块、`if`、`while`、`for`、`match`、
`record`、数组和调用都是表达式，块的值是最后一条不带分号的语句；`{}` 恒为
块、`[]` 恒为数据、`()` 恒为调用与分组；缩进无意义，语句用 `;` 结束。

本仓库是它的 **stage0 实现**——也就是自举链的第一级：

```
.mud 源码  --nblc(stage0, Python)-->  固定格式的 C  --cc-->  可执行文件
                                      + nbrt（C 运行时，单独编译）
```

`nblc` **只产 C 文本，从不调用外部程序**；`cc` 由外层的 `build.py` 或
`tests/run.py` 调用。仓库里还有：

- 冻结规范 [`spec/`](spec/)（`00`–`10` 冻结在 **v3.33**；`01`/`02` 随 **v3.35**
  单独更新：新增原语 `from_bytes`，并把字符串构造的成本模型写死；`11-types.md`
  自 **v3.43** 起：绑定固定类型、`lmb` 箭头类型、record 结构形状）；
- 标准库 `std/core/*`（薄绑定 + 纯 nblang 组合层）与 `std/c/*`（外部 C 库绑定，
  接口见 [`spec/10-std-c.md`](spec/10-std-c.md)）；
- C 运行时 `runtime/nbrt.h` + `runtime/nbrt_*.c`（五个编译单元，编成静态库
  `libnbrt.a`；物理划分见 `02` §3）；
- 自举实现 [`stage1/`](stage1/)（S1：用 nblang 重写的 nblc，与 stage0 逐字节
  相同的 C 产物，fixpoint 已通过）；
- 140 项回归测试 + 一组单独跑的性能护栏（`tests/perf.py`）、VS Code 语法高亮
  扩展、若干示例程序。

性能（v3.36，同一台 aarch64/Android/clang 21，5 次取最优）：stage1 自举
编译自己 **467 ms**，同输入 stage0（Python）678 ms —— **原生版快 1.45 倍**；
峰值 RSS 159 MB。v3.35 时这两个数是 1458 ms / 627 ms / 2193 MB，差的 3 倍
几乎全是"每个块都建作用域、每个槽都分配名字"（见 `spec/changelog.md` v3.36）。

**stage0 已冻结（tag `v3.36-genesis`）。** 它是语义参考与锚点，不再接受新功能；
从此语言/降级的改动只进 `stage1/`，链子变成
`stage0（仅用于重建锚点） -> old nblc -> mainline stage1 -> 自举`，
逐字节判据从"和 Python 版一致"换成 fixpoint + `tests/golden` 的产物形状 diff。
完整流程（含"新特性必须两步走"这条挡死循环的规则）见
[`docs/bootstrap.md`](docs/bootstrap.md) 与 [`stage0/FROZEN.md`](stage0/FROZEN.md)。

当前状态：**S0 完成并冻结；S1 完成** —— [`stage1/`](stage1/) 是用 nblang 重写的
nblc，命令行、词法、语法、模块扫描、降级、C 生成全部就位，与 stage0 的
`-tokens`/`-ast`/`-deps`/`-ir`/`-c`/C 产物逐字节相同，fixpoint（c0 = c1 = c2）
通过（详见 [`stage1/README.md`](stage1/README.md)）。
下文如实记录实现与规范之间的全部偏差，见[已知偏差与规范缺口](#已知偏差与规范缺口)。

---

## 现在能做什么

- 多模块程序：`import("std/core/io")` 从搜索路径解析，`main` 是唯一入口；
- 值：int（64 位有符号）、float（fp64）、str（UTF-8/字节）、arr、record、
  function、null、handle（FFI）；
- 十六进制字面量（`0x…`）与十进制共用 int64 值域，越界是编译错误；
- 浮点字面量超出 binary64 范围是编译错误（`float literal out of range`）；
  计算产生的 `±∞` / NaN 不受影响；
- `main` 的元数不在编译期检查：入口以 0 个实参调用，需要实参是运行期
  `arity: want <N>, got 0` panic（静态看不出一个值的元数，08 §2.1）；
- 同名不同文件是编译错误 `duplicate module name: <名>`（08 §1）；
- 编译期名字解析：找不到名字是**编译错误**，不是运行期 panic；
- 闭包与递归（含相互递归）、`if/else`、`while`、`for`、`match`、`break/continue/return`；
- FFI：`c_header` / `c_link` / `c_bind_func` / `c_bind_value`，覆盖 `math`、
  `ctype`、`stdio`、`stdlib`、`time`、`zlib`；
- 确定性的 C 产物：同一份源码两次编译逐字节相同，`-Wall -Wextra -Werror` 干净；
- 调试输出（`-V`）：scan/parse/lower/emit 各阶段摘要写 stderr。

---

## 快速开始

### 依赖

| 依赖 | 要求 | 说明 |
|---|---|---|
| Python | 3.9+ | 只跑 stage0，不需要第三方包 |
| C 编译器 | C11 | `cc` 不认识时会读 `CC` 环境变量，默认 `gcc` |
| zlib（可选） | `zlib.h` + `libz` | 缺的时候 zlib 相关用例自动 SKIP |

已验证环境：Windows + MSYS2 gcc 16.2（UCRT）+ Python 3.14。Linux/macOS 上的
gcc/clang 应该同样可用，但仓库没有 CI。

### 跑一个程序

```sh
# 编译并运行 hello
python build.py examples/hello.mud --run
# -> hello, nblang

# 交互式猜数字（根目录版；可带随机种子）
python build.py guess.mud --run
python build.py guess.mud --run -- 12345

# 玩具程序：汉诺塔 / 素数筛 / 帕斯卡三角
python build.py toy.mud --run

# wc：从文件或 stdin 读
python build.py examples/wc.mud --run -- README.md
python build.py examples/wc.mud --run < README.md
```

`build.py` 默认把产物放在 `build/<源文件名>`（Windows 上带 `.exe`），
生成的 C 默认不保留（`--keep-c` 可以留下）。

### 单独用 nblc

```sh
# 只生成 C（不编译）。nblc 不产可执行文件，-o 写 .exe 会得到一条 warning。
python stage0/nblc.py examples/hello.mud -I . -o build/hello.c
gcc -std=c11 -O2 build/hello.c build/libnbrt.a -o build/hello

# 只看前端（scan/parse/validate），不写任何文件
python stage0/nblc.py -c examples/hello.mud -I .

# 打印依赖图 / 降级 IR / token / AST
python stage0/nblc.py -deps examples/hello.mud -I .
python stage0/nblc.py -ir   tests/ir/basic.mud -I .
python stage0/nblc.py -tokens tests/cli/syntax.mud
python stage0/nblc.py -ast    tests/cli/syntax.mud
```

---

## 一条命令发生了什么

`build.py` 做三件事，`nblc` 只做第一件：

```
build.py:  nblc file.mud -I . -o build/x.c     # .mud -> C（纯文本）
           cc -c runtime/nbrt_*.c -o build/nbrt_*.o # 运行时库（每次重编）
           cc x.c libnbrt.a -o x                 # 链接
```

- **两个编译单元**：生成的 C 只负责用户代码；运行时是仓库里的真 C 源码
  `runtime/nbrt_*.c`，由 `build.py` 单独编成 `build/libnbrt.a` 后链接
（`02` §3 v3.33：物理组织不限；`.libs` 里的 `-lnbrt` 是逻辑名）。
- `runtime/nbrt.h` 是公共声明，`nblc` 在编译期读它并**原样嵌进生成的 C**
  （09 §8：先 `#include`，再 runtime 原型）。所以 `nbrt.h` 里不允许有注释、
  版本号、include guard——这些会跟着进产物；这条有静态检查兜底。
- **目录约定**：`stage0/`、`runtime/`、`std/` 是源码；`build/` 只放产物
  （`.o`、可执行文件、测试中间物），两者不混。
- `-I .` 让模块名 `std/core/io` 解析到仓库根下的 `std/core/io.mud`；
  `build.py` 总是把仓库根加进搜索路径。

### 一次链接的产物

除了可执行文件，`nblc` 还会在 C 输出旁边写一个 `<输出>.libs`：每行一个
`-l<名字>`，顺序按 09 §8（模块初始化顺序 + 模块内源码顺序，去重保首次），
`nbrt` 排在第一个。`build.py` 读到这些 flag 后把 `-lnbrt` 换成
`build/libnbrt.a`，其余原样交给 `cc`。产物写 stdout（没给 `-o`）时不生成
`.libs`，只在 stderr 打一条 note 列出第三方库（不含 `nbrt`）。

---

## 命令行参考

### `nblc`（stage0 编译器）

```
nblc [-tokens|-ast|-ir|-S|-c] [-I DIR] [-deps] [-o PATH] [-v] [-V] file.mud
```

| 选项 | 行为 |
|---|---|
| （默认） | 生成 C 源码。给了 `-o` 写文件，否则写 stdout |
| `-c` | 只跑前端（scan/parse/validate），不生成任何东西 |
| `-tokens` | 打印 token 流，每行 `<kind> <text> @<line>:<col>`；字符串按 04 §5.1 转义（快照测试用） |
| `-ast` | 打印与源码同形的紧凑 AST；浮点用 `%.17g` 并补 `.0`（快照测试用） |
| `-ir` | 打印 09 §9 的降级文本；首行 `@<模块名>:<行>`，立即数按 04 §5.1（快照测试用） |
| `-S` | S5 才定义；现在报用法错误并退 2 |
| `-I DIR` | 追加模块搜索目录，可重复；**排在默认搜索路径最前** |
| `-deps` | 打印 `<模块名>: <依赖1>, <依赖2>`，一行一模块、按初始化顺序；无依赖写 `-` |
| `-o PATH` | 输出路径。不产可执行文件；非 `.c` 后缀会 warning |
| `-v` / `--version` | 打印版本：stage0 冻结为 `nblc 0.3.0`，stage1 随修订走（当前 `nblc 0.3.48`） |
| `-V` / `--verbose` | 打开 debug 消息（stderr），不影响 C 产物 |

退出码（01 §12）：**0** 成功；**1** 编译错误；**2** 用法错误或编译器内部
不变量被打破。`-tokens/-ast` 等模式的产物写 stdout，消息一律写 stderr，
错误/警告带源位置。

### `build.py`（一站构建脚本）

```
build.py file.mud [-o PATH] [--nblc PATH] [--cc CC] [--cflags FLAGS]
                  [--release] [--keep-c] [--emit-only] [-V]
                  [--run [-- ARG...]]
```

| 选项 | 行为 |
|---|---|
| `-o PATH` | 可执行文件路径（默认 `build/<源文件 stem>`） |
| `--cc` | C 编译器（默认 `$CC` 或 `gcc`） |
| `--cflags` | 编译/链接 flag（默认 `-std=c11 -O2`） |
| `--nblc PATH` | 用哪个编译器（默认 `stage0/nblc.py`；也可指向 stage1 产物） |
| `--release` | 把 `--release` 转给 nblc：不生成 panic 位置插桩（09 §6.1）。stage0 冻结没有这个开关，需要配 `--nblc build/stage1-nblc.exe` |
| `--keep-c` | 保留生成的 C 与 `.libs` |
| `--emit-only` | 只生成 C，不编译不链接 |
| `-V` | 把 `-V` 转给 `nblc`，打印各阶段摘要 |
| `--run` | 构建成功后运行；`--` 之后的参数原样传给程序 |

`build.py` 会按 **runtime 源码 + `--cc` + `--cflags` 的内容指纹**缓存
`build/libnbrt.a`：改 `runtime/` 或换编译参数自动失效，否则跳过重编
（省 ~0.7 s）。迭代时可以配合 `--cflags "-std=c11 -O0"`：产物慢一些，
但 C 侧的编译时间从 ~1 s 掉到 ~0.2 s（生成 C 本身只要 0.15 s）。

`build.py` 的退出码：0 成功；1 `nblc`/`cc` 失败；`--run` 时返回被运行程序的
退出码。

### 自举版编译器（`bootstrap.py`）

`build.py` 用 **stage0**（Python）编译 stage1，所以得到的 stage1 是"stage0
的产物"，一定是 debug 构建（stage0 冻结、不认识 `--release`）。想要性能更好
的自举版，走 `bootstrap.py`：

```
python bootstrap.py                      # B0 = stage0(stage1)
                                         # B1 = B0 --release(stage1)  <- 最终产物
                                         # B2 = B1 --release(stage1)  验 fixpoint
```

产物默认在 `build/bootstrap/nblc`（Windows 加 `.exe`），它是**用 nblang 版
编译器生成、且以 release 模式构建**的 nblc：没有 `nb_set_here` 插桩，体积更
小、执行更快。脚本会逐轮比较生成的 C 文本（release 链的 fixpoint）、检查
"编译器自身用哪种模式构建不影响它生成什么"（默认模式产物 == stage0 产物），
最后打印 B0 与自举版的编译耗时/体积对比。

| 选项 | 行为 |
|---|---|
| `-o PATH` | 最终产物路径（默认 `build/bootstrap/nblc`） |
| `--iterations N` | 自举轮数，至少 2（默认 2，最后一轮验 fixpoint） |
| `--debug` | 自举版也用 debug 模式构建 |
| `--keep-c` | 保留各轮生成的 C |
| `--no-bench` | 跳过性能对比 |
| `--cc` / `--cflags` | 透传给 C 编译器 |

本机实测（Windows / gcc 16，编 stage1 自己）：B0（stage0→stage1，debug）
1.53 s、1.42 MB；自举版（stage1→stage1，release）1.45 s、1.30 MB——约 5%
更快、8% 更小。**默认模式**下两者产物逐字节相同（自举脚本会验），所以这
份收益纯粹来自 release 构建；`--release` 是 stage0 冻结后 stage1 自己的
能力，这也是"自举版比 stage0 产物更好"的唯一来源。

v3.35 的字符串成本模型让这两个数字各降了约 5%（改造前 B0 1.62 s、自举版
1.54 s）。`tests/perf.py` 把自举版编译 stage1 的耗时也列进性能护栏
（target 1.2 s / alarm 2 s）：1.45 s 目前落在两者之间——没到 target，但
离回归线还远，收紧阈值前得先让编译器在字符串之外更快。

---

## 语言速览

规范 [`spec/00-syntax.md`](spec/00-syntax.md) 是权威定义，这里只给阅读代码
所需的轮廓。

### 源文件

- UTF-8，按**字节**处理；字符串长度、索引、列号都以字节计；
- 扩展名 `.mud`；空白（空格/制表/换行/`\r`）等价，缩进无意义；
- 注释是 `;;` 到行尾；单独的 `;` 是语句结束符，不是注释；
- 没有链式比较（写 `a < b and b < c`）。

### 绑定、块与值

```nblang
let x = 3;              ;; 只读；再赋值 panic `immutable: x`
var y = 4;              ;; 可写
y = y + 1;              ;; 赋值是语句，不是表达式

let z = { let t = 3; t };   ;; 块是表达式，值 = 最后一条不带 ; 的语句
let w = { let t = 3; t; };  ;; 尾表达式的分号 -> 值是 null
```

- 同名重复绑定是编译错误 `duplicate binding: x`；要遮蔽就开新块；
- `let` 只冻结**绑定**，不冻结内容：`let p = record[ x: 1 ]` 之后 `p.x = 2`
  合法，`p = record[…]` 非法；
- 赋值目标只有三种：`x`、`p.f`、`a[i]`。链必须从名字出发，**不能以调用
  结尾**（`f().x = 1` 是编译错误）；`p.f` 等价 `set_field`、`a[i]` 等价
  `set_at`；
- 绑定槽位先建立、后求值右侧，所以右侧可以引用自己（递归、相互递归都靠这个）。

### 函数

函数只有一种产生方式 `lmb`；命名函数就是把它绑定到名字上：

```nblang
let fib = lmb (let n) {
  if n < 2 { n } else { fib(n - 1) + fib(n - 2) }
};

let twice = lmb (let f) { f(); f() };
twice(lmb () { io.say("hi") });
```

参数写成 `lmb (let p, var q) { … }`：`let`/`var` 同样是只读/可写。
没有 `func`、没有默认参数、没有变参。

### 控制流与 match

```nblang
if n < 0 { say("neg") } else if n == 0 { say("zero") } else { say("pos") };

var i = 0;
while i < 10 { i = i + 1 };

for let v in xs { say(v) };     ;; 每轮新建，v 只读；for var v 则可写
for var v in xs { v = v * 2 };  ;; 改 v 不影响原数组

let name = match code {
  200 -> "ok",
  404 -> "missing",
  null -> "none",
  _ -> "other",
};
```

`while`/`for` 的值恒为 `null`；`match` 的模式只有字面量、`null`、`_`，可以带
守卫：`200 if verbose -> "ok"`。

### 记录与数组

```nblang
let p = record[ x: 1, y: 2 ];   ;; 字段名是裸符号，不是字符串
say(p.x + p.y);
p.x = 10;                       ;; 内容可改（见上）

let xs = [1, 2, 3];             ;; 定长数组
xs[1] = 99;
say(xs[0] + xs[2]);
```

数组是定长原语（`filled/len/at/set_at/slice/grow`）：`grow(a, n)` 返回长度 n
的**新**数组（纯函数，前 len(a) 个元素照抄、其余 null，不能缩短）。“可增长”
是 `std/core/vec` 用 nblang 写的库：分块布局（每块 32，字段 `blocks`/`size`，
02 §3.2.1），`reserve(v, n)` 预先要够容量。`[x: 1]` 不是记录，记录必须带
`record` 前缀。

### 模块

一个 `.mud` 文件 = 一个模块；模块的值是一个记录。

```nblang
;; main.mud
let io = import("std/core/io");     ;; import 只能出现在顶层 let 右侧
let say = io.say;                   ;; 一行别名

let main = lmb () { say("hi") };

export main;                        ;; 导出决定模块记录里有哪些字段
```

- 入口 = 可达模块中**唯一导出 `main`** 的那个，在全部模块初始化完成后调用；
- 顶层语句是初始化：首次被 import 时执行一次，依赖在前（后序）；
- 模块名只含 `[A-Za-z0-9_/]`，子目录就是名字前缀（`lib/parse/expr.mud` →
  `import("parse/expr")`）；
- 搜索顺序：`-I` 目录（按给出顺序）、入口目录、`<入口目录>/lib`、
  `$NBLANG_PATH`。

### FFI

`c_header` / `c_link` 是顶层语句，`c_bind_*` 是**普通表达式**——任何模块、
任何位置（包括 `lmb` 函数体里）都能写（07 §1，v3.21）：

```nblang
c_header "zlib.h";                                     ;; 往生成的 C 里加 #include
c_link "z";                                            ;; 往 <输出>.libs 里加 -lz

let compress2 = c_bind_func("compress2",
                            [out_bytes, str, int], bytes);  ;; 参数角色顺序 = C 形参顺序
let seek_set  = c_bind_value("SEEK_SET", int);              ;; 每次读取都重新求值

export compress2, seek_set;
```

参数角色是**标量转换**：`int`（C `int64_t`）、`float`（C `double`）、`str`
（C `const char*, size_t`，buffer-aware 的 API）、`cstr`（C `const char*`，
只认 NUL 的 API）、`value`（`NbVal`，不检查）、`handle`（`void*`，语言 `null`
传 `NULL`）、`out_bytes`（`char*, size_t*`，容量走指针、C 写回长度）、
`out_buf`（`char*, size_t`，容量是值、长度取 C 返回值）、`int_ptr` /
`float_ptr`（在 arena 放一份标量，传地址给 C，只读）。返回角色：`int`
（`int64_t`）、`float`（`double`）、`str`（`const char*`，`NULL` → panic
`null str`）、`handle` / `handle!`（`void*`）、`status`（`int64_t`，0 成功）、
`bytes`、`none`。只有 `value` 走 `NbVal` 通道，只用于绑 nbrt 自己的函数。

`bytes` 的长度来源：有 `out_bytes` 就取它写回的 `size_t`；只有 `out_buf` 就取
**C 的返回值**（<0 当 0，>容量按容量截断）；两者都没有是绑定期编译错误，
两者同时出现也报错。

**`std/core` 的原语绑定参数角色一律写 `value`**（02 §3，`rest` 除外）：类型
检查在 runtime 内部做，消息统一成 `<原语名>: want <期望类型>, got <type>`
（期望类型的写法取 02 §3 各条目的「角色」列，比如 `want int`、`want str or
arr`、`want str, arr or rec`），不会出现 `nb_` 前缀。

例外只有两处：

- **`std/c`**：绑的是别人的 C 函数，`<who>` 就是 `c_bind_func` 第一个实参的
  符号串（`compress2: want float, got int`）。
- **`std/core/record` 的 `field` / `set_field` / `has_field`**：键走
  `(const char*, int64_t)` 的常量通道（`p.x` 直接降级成
  `nb_field(p, "x", 1)`，09 §5.13），不能改成 `value`。它们的类型错消息因此
  保留 `nb_field` / `nb_set_field` / `nb_has_field` 前缀（01 §9.5 明文豁免）。

**聚合类型不经编译器**：`c_bind_field` / `c_bind_field_set` 读写结构体字段，
`c_bind_deref` / `c_bind_deref_set` 读写 `*(T *)p`，`c_bind_alloc(T)` 在 arena
里分配 `sizeof(T)` 并清零。类型名与字段名**原样拼进生成的 C**，偏移由 `cc`
算；编译器不认识 `struct tm`，类型名拼错就是 `cc` 的编译错误（07 §4.1）：

```nblang
c_header "time.h";
let tm_year = c_bind_field("struct tm", "tm_year", int);   ;; handle -> int
let tm_alloc = c_bind_alloc("struct tm");                  ;; -> handle
let localtime = c_bind_func("localtime", [int_ptr], handle);
```

绑定层没有逻辑：角色转换、panic 全在 runtime 的 glue 辅助里完成；glue 的
形状与 `<idx>` 编号见 07 §8（`<idx>` 按模块内源码位置升序，两份实现必须一致）。

### 错误与 panic

| 类别 | 时机 | 表现 |
|---|---|---|
| 编译错误 | scan/parse/validate/lower | `file:line:col: error: <msg>`，退 1 |
| 参数个数 | 调用时 | `panic: <file>:<line>:<col>: <fn>: want N args, got M`，退 2 |
| 语义错误 | 运行期 | `panic: …`（类型、越界、除零、不可变、未初始化等），退 2 |

panic 的 `file` 是**模块名**（04 §1）：入口取命令行文件名的**清洗过的
basename**（`nblc dir/main.mud` → `main`、`foo-bar.mud` → `foo_bar`、
`2pass.mud` → `_2pass`），其余模块取 `import("…")` 里的字符串。
诊断、panic 位置、`-deps` 一律只显示模块名，不显示解析出的物理路径。
`std/core/io` 的 `panic`、`exit` 是语言侧入口；编译器内部不变量被打破也走
panic 语义（退 2）。

---

## 目录结构

```
stage0/              编译器（Python）
  nblc.py            命令行 + 流水线：scan → parse → validate → lower → emit
  lexer.py           词法（按字节、字节列号）
  modules.py         扫描期：模块名解析、export、依赖图、入口、跨模块校验
  parser.py          语法分析 + AST + -ast 输出
  lower.py           编译期名字解析 + AST → 降级语句 + FFI glue（09 §1–§7）
  emit_c.py          降级结果 → 定长格式 C 文本（09 §8）+ -ir 文本
  runtime_h.py       定位并读取 runtime/nbrt.h 的薄包装（供 emit_c 使用）
  messages.py        错误/警告/提示的着色输出与计数
  util.py            版本与常量
runtime/             C 运行时源码（不是产物）
  nbrt.h             公共声明：类型、extern 全局、全部 nb_* 原型；原样嵌进生成的 C
  nbrt_core.c        平台/arena/panic/启动
  nbrt_value.c       值/运算符/字符串数字原语
  nbrt_data.c        作用域/闭包/rec/arr/迭代
  nbrt_io.c          文件/终端/环境/命令行
  nbrt_ffi.c         FFI glue 辅助
  nbrt_internal.h    五个 .c 之间的私有接口（不嵌入产物）
                     以上编成 build/libnbrt.a，与生成的 C 链接
std/                 标准库（.mud）
  core/              薄绑定 + 纯 nblang：array record string io fs type vec map sort set
  c/                 外部 C 库绑定：math ctype stdio stdlib time zlib
examples/            示例：hello / fib / wc / math_demo / guess
editors/vscode/      VS Code 语法高亮扩展（无 LSP）
tests/               回归测试：运行 / 编译错误 / CLI 快照 / IR 快照 / golden C
  golden/            codegen 形状快照（整份生成的 C；--update 重新生成）
docs/                bootstrap.md：自举链、stage0 冻结策略、两步走规则
                     perf-plan.md：性能方案（现状测量 + A~E 五个候选 + 预期）
                     memory-plan.md：内存回收方案（保守标记-清除 GC，默认启用，NB_GC=0 关闭）
                     syntax-freeze.md：v4 静态语法冻结基线（Library Syntax 1.0）
                     types-plan.md：类型推断与 record 静态形状的落地计划
tools/               prof.py + prof_shim.c / prof_trace.c：编译器自身的剖析器
                     check_static.py：stage2 注解覆盖率检查
spec/                规范 00–11（活文档）+ changelog + guide
build.py             nblc + runtime + cc 的一站式脚本
bootstrap.py         stage0 → stage1 → stage1 的自举链（--from 支持 N-1 自举）
guess.mud            仓库根目录的猜数字程序
toy.mud              仓库根目录的玩具程序
LICENSE              GPL-3.0
```

`build/` 是产物目录（已 gitignore）：`libnbrt.a`、可执行文件、测试中间物。

---

## 实现架构

### 流水线

```
scan(入口)                          modules.py
  ├─ 读文件、tokenize
  ├─ 只看顶层形状：export / c_header / c_link / let x = import("m")
  ├─ 模块名 → 路径（-I 在前，然后入口目录、<入口目录>/lib、NBLANG_PATH）
  ├─ 判重（模块名不含 . / ..，直接比路径字符串）、环检测、file_id 分配
│  显示名一律是模块名；判重键是字符串（不做 abspath/normcase）
  └─ 入口 = 可达模块中唯一导出 main 的那个
逐模块 parse（各出独立 AST）         parser.py
validate（import 位置、跨模块字段；main 元数不查，c_bind_* 从 v3.21 起不限位置）
lower（编译期名字解析 + 09 的降级模板）  lower.py
emit_c（按 09 §8 拼 C 文本；-ir 输出 §9 的文本形式）  emit_c.py
```

每个阶段失败都带位置消息并退 1；只有内部不变量被打破才退 2。

### 编译期名字解析

`Sym` 在 lower 阶段解析成 `(depth, idx)`：

- 每个**有绑定**的块一个 `NScope`；`let`/`var` 按块内出现顺序编号，函数参数
  是函数体块的 0..k-1，`for` 变量是循环体块的 0 号槽；一个绑定都没有的块
  不建作用域（v3.36，09 §2.0）；
- 找不到名字是**编译错误** `unbound: x`（退 1），不是运行期 panic；
- 一个块的槽位在块入口一次性建出（名字/冻结位是编译期静态表 + 一次
  `memset` 成 tag `-1`），所以同块前向引用是运行期 `uninitialized: x`，
  跨块不会出现这个名字；
- 闭包捕获的是 `cur` 指针。**不逃逸**（块体内没有 `lmb`）的作用域放 C 栈上
  （`nb_scope_stack`），逃逸的才在 arena 上建（`nb_scope_new`）；
- 字符串字面量是函数内 `static NbStr`，求值只写 tag + 指针（`nb_str_ref`）。

### 运行期表示

- `NbVal` 固定 16 字节：`int64_t tag` + `union { int64_t i; double f; void *p; }`；
  tag 见 `spec/01-semantics.md §2`，未初始化槽是 `-1`；
- 堆对象：str / arr / rec / function（闭包）/ handle；`NScope` 是
  `{ parent, n, slots, names, frozen }`——`names` / `frozen` 指向编译期静态表
  （只给 panic 文本和只读检查用），槽位本身在栈或 arena 上；
- record 字段访问带**每调用点下标缓存**（`nb_field_c`）：字段顺序建好就不变，
  同一处访问几乎总命中；
- arena 按 1MB 块分配、16 字节对齐、只增不减；耗尽直接写
  `panic: out of memory\n` 后 `_Exit(2)`，不做 malloc；
- panic 输出 `panic: <file>:<line>:<col>: <msg>`，直接写 fd 2 后 `_Exit(2)`；
  当前语句位置由 runtime 的 `nb_here` 持有，生成代码只调 `nb_set_here(f, l, c)`
  写它（09 §6），不碰 `NbHere` 的字段布局；
- Windows 用 CRT 的 `_read/_write/_open/...`，POSIX 用 `<unistd.h>`；平台差异
  只在 runtime 里，语言与生成的 C 不分平台。

### 生成的 C

- 每个 nblang 函数 → 一个 C 函数
  `static NbVal fn_<k>(NScope *env, NbVal *argv, int64_t argc)`；
- 每个模块的顶层语句 → `static NbVal init_<模块>(void)`，模块记录存在
  `NbVal nb_mod_<mangled>`（`_`→`_U_`、`/`→`_S_`，09 §3：必须单射）；
- 函数体是**平坦的 goto 风格**：开口处一次性声明 `t*` / `a*`，之后是直线语句，
  作用域用 `cur = save*` 显式进出，没有嵌套花括号；**每条语句前一行**
  `nb_set_here(file_id, line, col);`；
- 顶层声明顺序：`#include` → **原样嵌入的 runtime 声明块** → 文件表 →
  `nb_mod_*` 全局 → FFI glue → `fn_*` 前置声明 → `fn_*`/`init_*` → `main`；
- 文件表 `nb_file_names` / `nb_file_count` 由生成的 C 定义，runtime 只
  `extern`，panic 时用它把 `file_id` 换回模块名（存的就是模块名，不带 `.mud`）。

### 确定性

`spec/09-lowering.md §8/§10` 对产物的要求（测试逐条锁住）：

- 4 空格缩进、`\n` 换行、不折行、函数体内不空行；stdout 也统一走 LF
  （不随 Windows 文本模式翻译成 CRLF）；
- 不写注释、不写版本号/时间戳/绝对路径；
- 同一份源码两次编译逐字节相同；
- 生成的 C 加 `-Wall -Wextra -Werror` 零 warning。

临时变量按**后序遍历**编号；函数编号按降级顺序分配；模块顺序由依赖图后序
决定；`file_id` 按扫描发现顺序分配。这些规则保证“编号只取决于源码”，
不受哈希顺序、文件名、文件系统状态影响。

### FFI 路径

每个带 `<idx>` 的绑定（`c_bind_func` / `c_bind_field` / `c_bind_field_set` /
`c_bind_deref` / `c_bind_deref_set` / `c_bind_alloc`）在生成的 C 里展开成两个
函数（07 §8）：

- `nb_c_<mangled>_g<idx>`：做角色转换并调用 C（或读写字段/指针）；`<idx>` 是
  模块内六种绑定按**源码位置**（行、列）升序的编号；
- `nb_wrap_<mangled>_g<idx>`：套成 `(NScope*, NbVal*, int64_t)` 闭包 ABI，
  三行适配器；
- 字段/解引用/分配走 07 §8.2 的固定形状：字段表达式是
  `((T *)h->p)->f`、`*(T *)h->p`、`nb_arena_zero(sizeof(T))`，`T` 与 `f`
  原样拼进 C，偏移由 `cc` 算；
- `c_bind_value` 生成 `nb_v_<mangled>_<binding>` 零参 getter；
- 角色校验、返回转换、`status`/`handle!`/`null str`/`null handle` 的 panic
  由 runtime 的 `nb_arg_*` / `nb_scalar_*` / `nb_str_take` / `nb_panic_*` 完成；
- **关闭类符号表**（07 §5.1）：`close fclose pclose closedir free munmap
  destroy release` 命中时，调用完把 handle 内部指针置空，再用即
  `closed handle`。这是全项目唯一"按符号名决定语义"的地方，登记为已知债务。

这些符号不出现在任何 `.mud` 里，是编译器与 runtime 的私有契约。

### `std` 分层

| 模块 | 内容 |
|---|---|
| `std/core/io` | `read_fd write_fd open close isatty environment arguments exit panic` + `read_byte read_line read_all write say print` + `stdin/stdout/stderr` |
| `std/core/fs` | `file_exists read_file write_file` |
| `std/core/array` | `filled len at set_at slice grow` |
| `std/core/string` | `format join find split character_code character from_bytes parse_int parse_float to_string slice` |
| `std/core/type` | `type_of to_float to_int` |
| `std/core/record` | `field set_field has_field keys` |
| `std/core/vec` | `new push pop get set len reserve to_array`（分块布局，02 §3.2.1） |
| `std/core/map` | `new put get has remove keys len`（哈希 + 插入序，查找均摊 O(1)，02 §3.2.2 v3.34） |
| `std/c/*` | `math` `ctype` `stdio` `stdlib` `time` `zlib`（接口由 `spec/10-std-c.md` 规定） |

分层的目标（`spec/02-builtins.md §3`、`08-modules.md`）：runtime 只留
“语言写不出来的部分”（syscall、类型分派、边界检查），能写的组合逻辑一律用
nblang 写在 `std/core` 里。**`len` 只有 `std/core/array` 一个来源**（它同时
接受 str / arr / rec），`string` 内部用 `array.len` 但不导出第二份。

`format` 的实参是**数组**：`format("{} {}", [a, b])`。这是 v3.15 定下的接口
（02 §3.3）——语言没有变参声明（00 §3），`args` 的每个元素先 `to_string`
再一次性 `join`。`std/core/string`、`vec`、`map` 各自在内部私有绑定了
`nb_panic`：02 §3.0 的“唯一”约束的是**导出**，私有再绑定允许存在，否则
`io → string` 与 `string → io` 会成环。

v3.35 起字符串的**构造路径**按 02 §3.3.1 的成本模型实现：`to_string(int)`
把十进制字节写进模块级 scratch 数组，最后一次 `from_bytes` 成串（1 次分配，
与位数无关）；`format` 复用模块级片段数组，字面段用 `slice` 视图（不拷
字节）、实参用 `to_string`，最后一次 `join`（一次分配 + 逐段 memcpy）。
每个用 scratch 的函数各占一个模块级缓冲——`format` 转换实参时会调
`to_string`，共用一个数组就会互相覆盖（02 §3.3.1 唯一的坑）。实测与原文
的偏差（`format` 没走目标数组）见[已知偏差](#已知偏差与规范缺口)。

`std/c` 的六个模块（`math` `ctype` `stdio` `stdlib` `time` `zlib`）的导出名
与角色由 [`spec/10-std-c.md`](spec/10-std-c.md) 规定，属于规范而不是实现自定；
`std/core` 的绑定模块既不写 `c_link "nbrt"` 也不写 `c_header "nbrt.h"`（runtime
无条件链接、声明块无条件嵌入）。`std/c/time` 覆盖 `time` / `clock` /
`difftime` / `mktime` / `localtime` / `gmtime` / `CLOCKS_PER_SEC` /
`struct tm` 九个字段的读写 / `tm_alloc` / `strftime`（`[out_buf, cstr,
handle]`，长度取 C 返回值）。

---

## 测试

```sh
python tests/run.py              # 全部回归（当前 140 项）
python tests/run.py --nblc build/old/nblc   # 同一套用例跑在任意编译器上
python tests/run.py -k panic     # 只跑名字含 panic 的
python tests/run.py --update     # 用当前输出重写期望文件
python tests/perf.py             # 性能护栏（字符串构造 + 自举时长，单独跑）
```

| 目录 | 内容 |
|---|---|
| `tests/cases/*.mud` | 能编译运行的程序：`.in`（stdin）/ `.out`（stdout）/ `.err`（stderr）/ `.status`（退出码）/ `.args`（argv） |
| `tests/compile_errors/*.mud` | 必须编译失败：比对 `nblc` stderr 原文，期望退 1 |
| `tests/cli/*.mud` | `-tokens` / `-ast` / `-deps` 快照 |
| `tests/ir/*.mud` | `-ir` 快照 |
| `tests/golden/*.mud` | **生成的 C 全文快照**（`*-c` 文件）：锁 codegen 形状。stage0 冻结后，它是"产物长什么样"的唯一护栏 |
| `tests/perf/strings.mud` | 性能护栏程序：`to_string` / `format` 各 10 万次、`join` 10 万段，打印微秒数 |

### 自举链（stage0 冻结之后）

```sh
# 1) 锚点：只用 stage0 重建一次（tag v3.36-genesis 的编译器）
python bootstrap.py -o build/old/nblc

# 2) N-1 自举：上一版编译器编 mainline，并验 fixpoint
python bootstrap.py --from build/old/nblc -o build/mainline/nblc

# 3) 形状对拍：old 与 mainline 对全部语料逐字节相同
python stage1/tests/compare.py --ref build/old/nblc --build-with build/old/nblc

# 4) 行为回归：整套用例直接跑在 mainline 上
python tests/run.py --nblc build/mainline/nblc
```

完整说明（什么时候可以改 stage0、新特性为什么必须两步走）见
[`docs/bootstrap.md`](docs/bootstrap.md)。

`tests/perf.py` **不进默认回归**：绝对耗时会随机器负载抖，阈值分两档
（`target` 内 PASS、超 target 但在回归线 `alarm` 内也算 PASS、超 alarm 才算
FAIL），只抓数量级退化。它覆盖的清单是 02 §3.3.1 的验收项：10 万次
`to_string` < 0.3 s、10 万次 `format` < 0.5 s、10 万段 `join` < 0.1 s（防
O(n²) 退化）、`bootstrap.py` 自举 < 1.2 s（报警线 2 s）。

`tests/cases/lib/` 与 `tests/compile_errors/lib/` 下是测试专用的小模块：
`prelude.mud` 把常用的 `io/string/array/type` 聚合成一个别名模块，
`pair.mud`、`mem_null.mud`、`zstatus.mud` 是 FFI/边界用例的辅助模块
（`zstatus.mud` 用 `c_bind_func` 直接绑 `compress2` 来覆盖 `status` 角色）。

另有六个静态检查：

1. `static/runtime_contract`：`runtime/nbrt.h` 里每个 `nb_*` 声明在
   `runtime/nbrt_*.c` 或头文件的 `static inline` 定义里有实现；`std/**` 里每个 `c_bind_func("nb_…")` 都在
   声明表里；`nbrt.h` 不许有注释（它会被原样嵌进生成的 C，09 §8）。
2. `static/deterministic`：同一份源码两次 `nblc -o` 的 C 逐字节相同；产物不含
   仓库绝对路径、版本号、`nblc`、注释、CRLF；并加 `-Wall -Wextra -Werror`
   编译一次，保证 09 §10 第 8 条。
3. `static/sidecars`：`.libs` 每行 `-l<名字>`、`nbrt` 在最前；写 stdout 时
   不生成 `.libs`，只在 stderr 提示第三方库（04 §8、07 §1）。
4. `static/names`：入口名清洗（basename、非法字符换 `_`、数字开头前置 `_`）、
   `<mangled>` 的单射性与例子、模块名段首规则、判重键的字符串拼法，以及
   现场生成的 fixture 验证 `duplicate module name`（04 §1、08 §1、09 §3）。
5. `static/panic_text`：所有用例的 `.err` 里不许出现 `nb_` 前缀——消息里
   的名字必须是语言层的（01 §9.5）。只放行 record 三处明文例外：
   `nb_field` / `nb_set_field` / `nb_has_field`。
6. 每个运行用例的 C 都用 `-Wall -Wextra` 编译。

覆盖范围：整数/浮点语义、字符串/数组/记录、闭包与递归、控制流与 match、
`array.grow`、分块 `vec`（跨块 push / reserve / to_array / 库层 panic）、
`map`、模块、FFI（math/ctype/stdlib malloc/rand/time/zlib，以及
`c_bind_alloc` / `c_bind_deref` / `c_bind_field` 全家的读写）、stdin 的
`read_line/read_byte/read_all/EOF`、文件读写、各类 panic（原语类型错的消息
用语言层名字，含 `grow` 三条与通用格式；record 三处例外也逐条锁住）、
`not` 的优先级、`c_bind_value` 的惰性绑定（两次读之间的 errno 变化）、
浮点字面量越界、编译期错误、CLI/IR 快照。zlib 是可选依赖，缺的时候相关用例
自动 SKIP。`time` / `time_tm` 只断言
确定性部分（常量 > 0、clock 不回退、difftime 的差、2026-12-13 的 wday/yday），
不断言具体时钟值。

### 剖析编译器自己

`tools/prof.py` 是这个项目的"profiler"：POSIX 上用 `SIGPROF` 采样
（`--mode posix`），Windows 上用 `-finstrument-functions` 计时
（`--mode trace`，慢 3~5 倍，只看占比）。v3.36 那 3 倍提速就是靠它定位的
（`nb_scope_new` 31 % / `nb_str` 11.6 % / `nb_field` 11.3 %）。

```sh
python tools/prof.py --runs 6 --top 20 --rss   # 顺带报栈峰值 / 峰值 RSS
python tools/prof.py --mode posix --input std/core/string.mud
gcc -std=c11 -O2 -I runtime tools/microbench.c build/nbrt_*.o -lm -o build/microbench  # 单点原语成本
python tools/bench.py --reps 12 --mode default   # 自编译耗时（交错测量，抗机器漂移）
```

现状与下一步的取舍写在 [`docs/perf-plan.md`](docs/perf-plan.md)：stage1 自编译
0.183 s，是冻结的 stage0（CPython，0.357 s）的 51%（v3.39 之前是 150%）。

### 加一个用例

```sh
# 运行用例：写 tests/cases/foo.mud，再补期望文件
cat > tests/cases/foo.mud <<'EOF'
let io = import("lib/prelude");
let main = lmb () { io.say("ok") };
export main;
EOF
printf 'ok\n' > tests/cases/foo.out

# stdin / argv / 退出码
#   foo.in      喂给程序的 stdin
#   foo.args    一行一个 argv（不含程序名）
#   foo.status  期望退出码（省略 = 0）
#   foo.err     panic 时比对 stderr
```

---

## 编辑器支持

[`editors/vscode/`](editors/vscode/README.md) 是一个只做语法高亮的 VS Code
扩展：`.mud` 自动识别为 nblang，覆盖关键字、v4 类型标注（`Option<T>`、
`vec<T>`、`map<K,V>`、`record[...]`、`fn(...)->...`、`str?`）、运算符、字符串、
数字、记录字段、函数调用、FFI 角色与注释。已打包为
`editors/nblang-0.2.1.vsix`。不含 LSP。

```sh
python editors/vscode/tests/check.py     # 静态自检（JSON、include、正则、示例）
```

装法见扩展目录的 README（`code --install-extension` / F5 调试）。

---

## 与规范的对应关系

| 规范 | 实现位置 |
|---|---|
| `00` 词法/文法/优先级 | `stage0/lexer.py`、`stage0/parser.py` |
| `01` 值/作用域/闭包/控制流/panic | `stage0/lower.py`、`runtime/nbrt_*.c` |
| `02` runtime 契约与 std 分层 | `std/**`、`runtime/nbrt.h`、`runtime/nbrt_*.c` |
| `03` 项目组织 | 本 README 的目录结构、`tests/` |
| `04` token/AST/流水线/命令行 | 各模块 docstring、`stage0/nblc.py` |
| `05` 自举 | 本文「路线图」 |
| `06` 路线图 | 本文「路线图」 |
| `07` FFI 角色与 glue | `stage0/parser.py`（校验）、`stage0/lower.py`（glue） |
| `08` 模块系统/扫描期 | `stage0/modules.py` |
| `09` 降级形状/确定性 | `stage0/lower.py`、`stage0/emit_c.py`、`tests/run.py` 的静态检查 |
| `10` `std/c` 接口 | `std/c/*` |
| `11` 类型/推断/record 形状 | 规范先行（见 `docs/types-plan.md`）；落地后归 `stage1/` 的推断 pass |

---

## 已知偏差与规范缺口

冻结版本：`00`–`10` 为 **v3.33**，`01-semantics.md` / `02-builtins.md` 随
**v3.35** 单独更新（`from_bytes` 与字符串构造的成本模型；`02` 还带着
v3.34 的 map O(1) 要求）。v3.15–v3.35 已把 stage0 / S1 的反馈逐条
吸收：09 的模板、`format` 的数组形式、FFI 返回角色的标量语义（`int` 是
`int64_t`）、glue 的两函数形状、关闭类符号表、`std/core/record`、02 §3.0
的“唯一约束导出”、`std/c` 的接口清单（`10`）、九种绑定形式与 `int_ptr` /
`float_ptr` / `cstr` / `out_buf`、`c_bind_*` 不限位置、`<idx>` 按源码位置
编号、`bytes` 的两种长度来源、`array.grow`、vec 分块布局与 `reserve`、赋值
目标规则、`map` 行为、模块名进文件表、调试输出的转义与浮点格式、`main`
元数、十六进制值域、`.libs` / `-deps` 格式、入口名清洗、`<mangled>` 单射、
模块名段首规则、`not` 优先级、比较的数值混搭、`c_bind_value` 的惰性绑定、
原语表的“参数类型”列、浮点字面量越界、判重键的字符串规则、
`duplicate module name`。

`11-types.md`（v3.43）是**规范先行**：绑定固定类型、`lmb` 箭头类型、record
结构形状；推断/检查 pass 的落地顺序在 `docs/types-plan.md`，落地之前 stage1
行为不变（运行期 panic 照旧）。

S1（[`stage1/`](stage1/)）与 stage0 共用同一套规范，产物逐字节相同；它自己那几处
"语言层拿不到"的差异（着色、errno 文本、panic 的 `%r` 等）单独登记在
[`stage1/README.md`](stage1/README.md) 的「已知差异」一节，不影响产出的 C。

### 当前没有语义缺口

早期版本登记过的差异（`unbound` 是编译错误、块值在恢复 `cur` 之前写出、
路径原语已删除、panic 文件名用模块名、`-ast` 浮点格式、`main` 元数、
十六进制值域、`.libs` / `-deps` 格式、入口名清洗、`<mangled>` 单射、
`c_bind_value` 不占槽、`==` / `<` 的数值混搭等）已经全部进规范或用测试锁住。
**当前实现与冻结规范之间没有已知的语义缺口。**

### 修订记录

- 2026-12-22 v4.129 `build.py` 默认编译器切到 stage2：
  - 默认 `--nblc` 优先查找 `build/bootstrap/nblc(.exe)`，找不到再依次回退
    `stage2/bin/nblc1(.exe)`、`stage2/bin/nblc(.exe)`；显式
    `--nblc stage0/nblc.py`、`stage1b/bin/nblc` 仍保持兼容；
  - `--release` 只对 Python stage0 保持拒绝，stage2/stage1b 正常透传；
  - 同步文档说明。
- 2026-12-22 v4.170 `return` 记录/数组字面量的泛型函数值特化：
  - `return record[f: make]` 等按当前函数返回类型调用 `__prop_lit_gv` 实例化
    字面量中的泛型函数；
  - 新增 `generic_return_literal_callback`；v4 332、tests/run 140、
    check_static 708、bootstrap fixpoint 3,141,435 bytes 通过；
- 2026-12-22 v4.169 赋值右值为记录/数组字面量的泛型函数值特化：
  - `r = record[f: make]` 等赋值按目标变量类型调用 `__prop_lit_gv` 实例化
    字面量中的泛型函数；
  - 新增 `generic_assign_literal_callback`；v4 331、tests/run 140、
    check_static 708、bootstrap fixpoint 3,140,622 bytes 通过；
- 2026-12-22 v4.168 尾表达式返回记录/数组字面量的泛型函数值特化：
  - 函数返回类型标注为 record/array 且尾表达式对应字面量时，调用
    `__prop_lit_gv` 按返回结构实例化字段/元素中的泛型函数；
  - 新增 `generic_tail_literal_callback`；v4 330、tests/run 140、
    check_static 708、bootstrap fixpoint 3,139,824 bytes 通过；
- 2026-12-22 v4.167 调用实参中记录/数组字面量的泛型函数值特化：
  - 实参为 record/array 字面量、形参为对应结构时，按形参字段/元素函数类型
    实例化字面量里的泛型函数符号（支持嵌套数组字面量递归传播）；
  - 抽出公共 `__prop_lit_gv` / `__record_gv`；
  - 新增 `generic_call_literal_callbacks`；v4 329、tests/run 140、
    check_static 708、bootstrap fixpoint 3,139,040 bytes 通过；
- 2026-12-22 v4.166 记录/数组字面量中的泛型函数值特化：
  - 带类型标注的 record/array 字面量，字段/元素为泛型函数符号时按标注字段/
    元素函数类型实例化并记录值位置特化请求；
  - 顺带修复单字段非逃逸 record 栈分配路径的 `array.len(vals)`→`vec.len(vals)`
    循环上界错误；
  - 新增 `generic_literal_callbacks`；v4 328、tests/run 140、check_static 707、
    bootstrap fixpoint 3,125,990 bytes 通过；
- 2026-12-22 v4.165 记录字段赋值泛型函数值特化：
  - `r.f = make` 且字段类型为具体函数类型时，按字段类型实例化泛型函数并记录
    值位置特化请求；
  - 新增 `generic_field_assign_callback`；v4 327、tests/run 140、check_static 707、
    bootstrap fixpoint 3,107,953 bytes 通过；
- 2026-12-22 v4.164 `return` 语句泛型函数值特化：
  - `return make;` 且当前函数返回类型为具体函数类型时，按返回类型实例化
    泛型函数并记录值位置特化请求；
  - 新增 `generic_return_stmt_callback`；v4 326、tests/run 140、check_static 707、
    bootstrap fixpoint 3,097,910 bytes 通过；
- 2026-12-22 v4.163 赋值语句泛型函数值特化：
  - `f = make`（目标变量带具体函数类型）按目标类型实例化泛型函数并记录
    值位置特化请求；
  - lower 赋值表达式重绑定特化闭包后写入变量；
  - 新增 `generic_assign_callback`；v4 325、tests/run 140、check_static 707、
    bootstrap fixpoint 3,087,423 bytes 通过；
- 2026-12-22 v4.162 函数尾表达式返回泛型函数值的单态化：
  - 函数返回类型标注为具体函数类型且尾表达式是泛型函数符号/模块字段时，
    按返回标注实例化并记录值位置特化请求（解包 `K_EXPR_STMT` 尾表达式）；
  - 新增 `generic_tail_callback_return`；v4 324、tests/run 140、
    check_static 707、bootstrap fixpoint 3,077,504 bytes 通过；
- 2026-12-22 v4.161 带函数类型标注的泛型函数值绑定：
  - `let f<fn()->int> = make;` 按绑定标注实例化泛型函数，记录值位置特化请求；
  - lower 对已按值特化的绑定跳过基础函数直调别名传播，保留重绑定闭包变量，
    调用时执行具体单态版本；
  - 新增 `generic_typed_callback_binding`；v4 323、tests/run 140、
    check_static 707、bootstrap fixpoint 3,067,003 bytes 通过；
- 2026-12-22 v4.160 跨模块泛型函数作为回调值：
  - 类型检查器的泛型函数值实例化识别 `mod.generic_fn` 字段实参；
  - lower 对模块导出字段 `m.f` 按调用点特化表生成重绑定闭包；
  - 新增 `generic_module_callback`；v4 322、tests/run 140、check_static 707、
    bootstrap fixpoint 3,056,262 bytes 通过；
- 2026-12-22 v4.159 泛型回调传给泛型高阶函数：
  - 泛型函数实参实例化后写回实参类型表，避免后续形参统一把外层泛型变量
    绑定回未实例化的符号多态类型；
  - `lmb<U>(f<fn()->U>){ f() }` 调用 `call(make)` 时能正确推断并生成
    `make<int>` 特化闭包；
  - 新增 `generic_function_value_generic_callback`；v4 321、tests/run 140、
    check_static 707、bootstrap fixpoint 3,049,680 bytes 通过；
- 2026-12-22 v4.158 泛型函数作为高阶回调值时的单态化：
  - 类型检查器在泛型函数符号作为实参、形参为具体函数类型时，按期望函数
    类型实例化泛型参数并记录值位置特化请求；
  - lower 在值表达式处按特化函数生成新闭包（复用基础闭包的 env），支持
    `call(make)` 等泛型函数作为回调传递；
  - 新增 `generic_function_value_specialize`；v4 320、tests/run 140、
    check_static 707、bootstrap fixpoint 3,049,516 bytes 通过；
- 2026-12-22 v4.157 局部泛型方法别名的 UFCS 脱糖：
  - 解析器扫描 `let`/`var` 名称不再局限于顶层，局部方法别名也能触发
    `x.g(args)` → `g(x, args)`；
  - 与函数别名特化表传播配合，局部保存的泛型方法别名可正常单态分派；
  - 新增 `generic_local_method_alias`；v4 319、tests/run 140、check_static 707、
    bootstrap fixpoint 3,029,107 bytes 通过；
- 2026-12-22 v4.156 泛型函数别名传播特化表：
  - lower 的 `let f = generic_fn` / `let f = mod.generic_fn` 别名传播复制
    `fn_specs`，调用别名时仍能选中具体单态版本；
  - 支持链式别名 `let g = f`；
  - 新增 `generic_function_alias`；v4 318、tests/run 140、check_static 707、
    bootstrap fixpoint 3,029,266 bytes 通过；
- 2026-12-22 v4.155 未标注参数的显式泛型函数单态特化：
  - 显式泛型函数（即使参数未写类型标注）统一登记为 `g:` 泛型调用点；
  - 显式/推断类型实参驱动单态展开，`lmb<T>(let x){ x<T> }` 可按 `cast<float>(3)`
    生成 float 版本并正确转换；
  - 新增 `generic_unannotated_param_explicit`；v4 317、tests/run 140、
    check_static 707、bootstrap fixpoint 3,027,780 bytes 通过；
- 2026-12-22 v4.154 静态错误去重：
  - `__hard` / `__hard_plain` 按最终诊断行去重，避免同一泛型约束错误在重复
    类型解析中打印多次；
  - v4 316、tests/run 140、check_static 707、bootstrap fixpoint 3,026,865 bytes 通过；
- 2026-12-22 v4.153 泛型类型声明约束传播检查：
  - 实例化泛型别名/枚举/newtype 时，若类型实参是带声明约束的外层泛型变量，
    检查其约束域是否是对应类型参数约束的子集；
  - 拒绝将 `<int,float,str>` 的 `T` 用于要求 `<int,float>` 的 `Box<T>`；
  - 新增 `bad_generic_type_bound_propagation`；v4 316、tests/run 140、
    check_static 707、bootstrap fixpoint 3,025,330 bytes 通过；
- 2026-12-22 v4.152 泛型特化键统一为类型参数：
  - 显式泛型函数有类型参数观测时，只按类型参数组合生成单态函数，不再同时
    生成按实参类型组合的重复版本；无类型参数观测时才回退实参域特化；
  - 特化表键与调用点类型参数/符号模板替换保持一致；
  - v4 315、tests/run 140、check_static 707、bootstrap fixpoint 3,023,627 bytes 通过；
- 2026-12-22 v4.151 泛型类型实参无法推断诊断：
  - 求解结束后，若泛型调用点仍有非泛型未知类型变量，在调用点报告
    `type mismatch: cannot infer generic type argument`；
  - 新增 `bad_generic_infer_ambiguous`；v4 315、tests/run 140、check_static 707、
    bootstrap fixpoint 3,022,869 bytes 通过；
- 2026-12-22 v4.150 枚举/Result 嵌套约束递归传播检查：
  - `__check_required` 对 `enum` 类型按变体/记录字段递归检查泛型约束；
  - 拒绝 `<int,float,str>` 的 `Result<T,str>` 传给要求 `<int,float>` 的泛型函数；
  - 新增 `bad_generic_enum_bound_call`；v4 314、tests/run 140、check_static 707、
    bootstrap fixpoint 3,018,849 bytes 通过；
- 2026-12-22 v4.149 函数类型约束递归传播检查：
  - `__check_required` 支持 `fn(T)->U` 参数/返回类型递归约束检查；
  - 拒绝 `<int,float,str>` 类型参数的函数值传给仅接受 `<int,float>` 的泛型
    参数（如 `fn(T)->T`）；
  - 新增 `bad_generic_fn_bound`；v4 313、tests/run 140、check_static 707、
    bootstrap fixpoint 3,017,356 bytes 通过；
- 2026-12-22 v4.148 泛型调用的约束传播检查：
  - 被调泛型参数要求声明约束时，检查调用方实参/外层泛型约束是否为其子集
    （含 arr/Option/record 字段解构递归检查）；
  - 拒绝 `<int,float,str>` 类型参数直接传给仅接受 `<int,float>` 的泛型函数；
  - 新增 `generic_call_bound_propagation`、`bad_generic_call_bound`；v4 312、
    tests/run 140、check_static 707、bootstrap fixpoint 3,015,539 bytes 通过；
- 2026-12-22 v4.147 泛型实例不收敛诊断：
  - 实例传播闭包在迭代上限后仍有新实例时，报
    `type mismatch: generic instantiation does not converge`，不再静默截断；
  - 覆盖多态递归无限展开（如 `grow<T>(x<T>){ grow([x]) }`）；
  - 新增 `bad_generic_nonconverge`；v4 310、tests/run 140、check_static 706、
    bootstrap fixpoint 3,004,497 bytes 通过；
- 2026-12-22 v4.146 泛型实例传播闭包：
  - 类型检查器记录每个调用点所属的外层泛型函数；从非泛型调用点得到
    外层具体实例后，迭代替换泛型方法体内嵌套调用的符号类型参数，为被调
    泛型函数补充具体 `tg` 实例；
  - 例 `via<T>(x<int>){ conv(x) }` 经 `via<float>` 自动触发生成 `conv<float>`，
    嵌套泛型调用真实分派到具体单态版本；
  - 新增 `generic_spec_closure`；v4 309、tests/run 140、check_static 706、
    bootstrap fixpoint 3,004,084 bytes 通过；
- 2026-12-22 v4.145 泛型约束定义处完整检查：
  - 显式泛型参数记录声明约束域；若函数体操作要求的类型集合不能覆盖整个
    声明约束（例如 `T: <int,str>` 中使用 `+` 只能覆盖 int），在定义处报
    `generic bound allows ...` 错误，不再静默收窄约束；
  - 新增 `bad_generic_bound_op`；v4 308、tests/run 140、check_static 705、
    bootstrap fixpoint 2,977,256 bytes 通过；
- 2026-12-22 v4.144 泛型单态化：符号类型参数与传递/递归分派：
  - 泛型类型参数变量记录名字，类型检查规范名支持符号形式（如 `rec{value:T}`）；
  - lower 在特化实例内按当前类型参数映射替换调用点的类型模板，使泛型方法体内的
    嵌套泛型调用和递归调用能分派到已生成的具体单态版本；
  - 新增本地类型模板替换辅助（不依赖 std string.replace）；
  - 新增 `generic_transitive_specialize`；v4 307、tests/run 140、
    check_static 705、bootstrap fixpoint 2,975,526 bytes 通过；
- 2026-12-22 v4.143 泛型单态化：推断类型参数（含返回类型推断）：
  - 调用记录保存泛型实参类型变量 id，分析结束时按求解结果规范化；
  - 即使调用未写显式类型参数，也能从实参/期望返回类型推断出具体类型参数，
    生成对应单态函数并按类型参数表分派；
  - 支持 `lmb<T>()<T>` 通过期望类型推断 `T` 自动特化；
  - 新增 `generic_inferred_return_typearg`；v4 306、tests/run 140、
    bootstrap fixpoint 2,969,027 bytes 通过；
- 2026-12-22 v4.142 泛型单态化：局部类型标注/转换加入类型参数替换：
  - lower 的 `__ann_scalar_ty`、`__simple_expr_ty`、`__type_name_of` 统一
    查询当前实例的 `__lt_params` 映射；
  - 泛型函数体内的 `let x<T>` 局部变量按具体标量类型去装箱，`expr<T>`
    静态类型也按实例解析，标量特化更完整；
  - 新增 `generic_local_type_substitution`；v4 305、tests/run 140、
    bootstrap fixpoint 2,963,988 bytes 通过；
- 2026-12-22 v4.141 显式类型参数驱动的泛型单态化与类型替换：
  - 调用点记录显式类型参数 `f<T>()` 的规范化类型名，按被调泛型函数聚合；
  - 即使类型参数不出现在实参中（`lmb<T>()<T>`），也按显式类型参数生成
    独立单态函数；
  - lower 增加类型参数替换表，将泛型体内的 `expr<T>` 转换按具体类型
    （int/float 等）生成；
  - 新增 `generic_explicit_typearg_specialize`；v4 304、tests/run 140、
    bootstrap fixpoint 2,960,955 bytes 通过；
- 2026-12-22 v4.140 泛型单态化：复合类型自动展开：
  - 类型检查器为每次泛型调用记录规范化实参类型（`arr<T>`、`record{...}`、
    `option<T>`、函数类型、enum/newtype 等），存为调用点类型表；
  - 泛型定义处放宽显式泛型函数注册条件，按调用点具体复合类型生成单态版本；
  - lower 优先使用调用点类型表选择特化函数，`lmb<T>(Box<T>)`、
    `lmb<T>(arr<T>)` 等框架自动展开为具体 C 函数；
  - 新增 `generic_composite_specialize` 回归；v4 303、tests/run 140、
    check_static 704、bootstrap fixpoint 2,942,739 bytes 通过；
- 2026-12-22 v4.139 空字符串共享静态对象：
  - `nb_str(..., 0)` 返回共享只读空字符串，减少空串对象分配；
  - stage2 自编译默认 GC：耗时约 1.51s → 1.42s，峰值 RSS 约 311–313MB；
    v4 302 通过；
- 2026-12-22 v4.138 空数组共享静态对象：
  - `nb_arr_new(0)` / `nb_arr_new_u(0)` 返回共享只读空数组，减少编译器
    大量空数组（AST 字段/空参数/空列表）分配；
  - stage2 自编译默认 GC：耗时约 1.66s → 1.51s，峰值 RSS 约 346MB → 311MB；
    bootstrap_new PASS（2,929,722 bytes）；v4 302；tests/run 140；
- 2026-12-22 v4.137 GC 哈希表增量维护：
  - 对象分配时插入哈希表、sweep 时后移删除（backward-shift），不再每次
    collection 全量重建哈希表；表在负载过高时按需 rehash；
  - stage2 自编译默认 GC：约 1.7s / 346MB（小幅改善）；
    v4 302 通过；
- 2026-12-22 v4.136 GC 对象头压缩：
  - `NbxGcHdr` 从 32B 压缩到 24B（移除未使用的 magic/pad，mark/kind 改
    uint8_t），降低每次分配的对象头开销；
  - stage2 自编译默认 GC：耗时约 1.8s → 1.7s，峰值 RSS 约 374MB → 346MB；
    bootstrap_new PASS（2,929,722 bytes）；v4 302；tests/run 140；
    check_static 703/703；
- 2026-12-22 v4.135 GC 默认自适应阈值：
  - 默认回收阈值改为 `max(64MB, live/2)`；显式 `NB_GC=n` / `gc.limit(n)`
    仍是固定阈值，GC 回归用例不变；
  - stage2 自编译默认 GC：耗时约 2.3s → 1.8s，峰值 RSS 约 326MB → 374MB
    （仍低于初始 488MB）；bootstrap_new PASS（2,929,722 bytes）；v4 302；
    tests/run 140；check_static 703/703；
- 2026-12-22 v4.134 GC 哈希表构建与范围跟踪优化：
  - GC 维护 live 对象计数与地址范围（分配时更新），不再每次 collection
    遍历对象表预扫描、填充临时对象数组；
  - 哈希表直接从 GC 链表构建；
  - stage2 自编译默认 GC：耗时约 2.8s → 2.3s，峰值 RSS 约 339MB → 326MB；
    bootstrap_new PASS（2,929,722 bytes）；v4 302；tests/run 140；
    check_static 703/703；
- 2026-12-22 v4.133 GC 精确哈希标记（去掉地址排序）：
  - 字符串 slice 改为拷贝字节，消除跨对象内部指针；
  - GC 标记用对象 payload 起始地址的开放寻址哈希表（O(1)），不再每次
    collection 对全部对象做地址基数排序；
  - stage2 自编译默认 GC：峰值 RSS 约 323MB → 339MB，时间约 3.2s → 2.8s；
    `tests/bootstrap_new.py` PASS（2,929,722 bytes）；v4 302；tests/run 140；
    check_static 703/703；
- 2026-12-22 v4.132 GC/运行时性能与内存优化第二批：
  - 运行时 `NbStr`/`NbArr`/`NbRec` 的 payload 与对象合并为单次 GC 分配，
    消除数百万次小 BLOB 分配与 32B 对象头开销；
  - GC 标记对对象自身范围内 payload 跳过重复查找；标记前做地址区间快速拒绝；
  - GC 64 位地址基数排序改 16 位 4 趟；free list 总量上限 16MB（超出直接 free）；
  - `typecheck.analyze` 结束后清空模块级类型缓存；
  - stage2 自编译默认 GC：峰值 RSS 约 488MB → 323MB，时间约 7.0s → 3.2s；
    `NB_GC=0` 对比约 819MB / 0.46s；
  - `tests/bootstrap_new.py` PASS（2,929,722 bytes）；v4 302；
    tests/run 140；check_static 703/703；
- 2026-12-22 v4.131 编译器中间数据提前释放（GC 内存/时间优化第一批）：
  - `run_frontend` 在 parse 后清空 module.tokens；`tc.mud` 同步；
  - `lower.lower` 每完成一个非入口模块即清空其 AST，保留入口 AST 供 typed export；
  - `run_compile` / `run_compile_lib` 在 `generate_c` 前清空 lower 的 IR 字符串；
  - 自编译峰值 RSS 约 488MB → 442MB，默认 GC 时间约 7.0s → 6.8s；
    bootstrap_new PASS（2,928,415 bytes）；check_static 703/703；
- 2026-12-22 v4.130 修正基准脚本 GC 默认：
  - `tools/bench.py`、`tests/perf.py` 不再通过 `env.setdefault("NB_GC","0")`
    强制关闭 GC；子进程默认继承运行时默认（GC 开启）；
  - 需要对比关闭 GC 时必须显式 `NB_GC=0`；
- 2026-12-22 v4.128 更新 `bootstrap.py` 到 stage2 主线：
  - 默认从 `stage1b/seed/nblc.c` 重建 stage1b 引导编译器，再用 stage1b 编译
    `stage2/nblc.mud`，产出自举版 `build/bootstrap/nblc`；
  - 自举链为 `stage1b seed -> stage2 B0 -> stage2 B1 -> stage2 B2`，
    B2 与 B1 的 C 产物保持一致作为构建稳定性确认；
  - `bootstrap.py` 只做构建与产物生成，回归/fixpoint/形状验证继续放在
    `tests/`（`tests/bootstrap_new.py` 等）；
  - 同步更新 `docs/bootstrap.md` 的当前 v4 自举链说明；
- 2026-12-22 v4.127 更新 `spec/guide.md` 到 v4 静态现状：
  - 重写上手指南：stage2 默认 strict、类型标注/类型集/泛型单态化边界、
    `Option/Result/?`、enum tag 收窄与穷尽 match、新糖（UFCS/pipe/defer）、
    map/set/sort/array/vec 新辅助、GC 默认开启与逃生口、已知边界；
- 2026-12-22 v4.126 `set.to_array`：
  - `std/core/set` 新增 `to_array(s)`（等价 keys(s)，返回 arr<T>）；
  - 新增 stage2 专属测试 `set_to_array`（输出 2/y）；
    v4 301 → **302**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,924,715 bytes）；compiler_strict 通过；check_static 703/703。
- 2026-12-22 v4.125 `sort.sorted_vec`：
  - `std/core/sort` 新增 `sorted_vec(v, cmp)`（返回排序后的新 vec）；
  - 新增 stage2 专属测试 `sort_sorted_vec`（输出 1/2/3）；
    v4 300 → **301**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,924,715 bytes）；compiler_strict 通过；check_static 702/702。
- 2026-12-22 v4.124 `gc.disable()` 便捷函数：
  - `std/core/gc` 新增 `disable()`（等价 `limit(0)`）并 export；
  - 新增 stage2 专属测试 `gc_disable_helper`（输出 1/0/1）；
    v4 299 → **300**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,924,715 bytes）；compiler_strict 通过；check_static 702/702。
- 2026-12-22 v4.123 `gc.limit` 程序内开关：
  - `gc.limit(0)` 关闭 GC（nbx_gc_on=0），`gc.limit(-1)` 或 `gc.enable()`
    重新开启，`gc.limit(n>0)` 设置阈值；
  - 新增 stage2 专属测试 `gc_toggle`（默认开 → limit(0) 关 → enable 开，
    输出 1/0/1）；
    v4 298 → **299**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,924,715 bytes）；compiler_strict 通过；check_static 701/701。
- 2026-12-22 v4.122 `map.from_arrays`：
  - `std/core/map` 新增 `from_arrays(keys, vals)`（长度不一致 panic
    `map: keys/vals length mismatch`）；
  - 新增 stage2 专属测试 `map_from_arrays`（输出 2/20）；
    v4 297 → **298**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,924,715 bytes）；compiler_strict 通过；check_static 701/701。
- 2026-12-22 v4.121 `vec.from_arr`：
  - `std/core/vec` 新增 `from_arr(arr<T>) -> vec<T>`；
  - 新增 stage2 专属测试 `vec_from_arr`（输出 3/6）；
    v4 296 → **297**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,923,007 bytes）；compiler_strict 通过；check_static 700/700。
- 2026-12-22 v4.120 set 函数式辅助：
  - `std/core/set` 新增 `filter(s, pred)` 返回满足谓词的新集合、
    `for_each(s, f)` 遍历集合；
  - 新增 stage2 专属测试 `set_functional`（输出 2/1/0）；
    v4 295 → **296**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,921,718 bytes）；compiler_strict 通过；check_static 699/699。
- 2026-12-22 v4.119 map 函数式辅助：
  - `std/core/map` 末尾追加 `map_values(m, f)`、`filter_keys(m, pred)`、
    `for_each(m, f)`（旧函数行号不变）；
  - 新增 stage2 专属测试 `map_functional`（输出 11/21/1/0/20）；
    v4 294 → **295**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,921,718 bytes）；compiler_strict 通过；check_static 697/697。
- 2026-12-22 v4.118 array/vec 谓词查找 `find_index`：
  - `std/core/array` 与 `std/core/vec` 末尾各追加 `find_index(xs, pred)`
    （命中返回下标，否则 -1；旧函数行号不变）；
  - 新增 stage2 专属测试 `array_vec_find_index`（输出 1/-1/1）；
    v4 293 → **294**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,916,251 bytes）；compiler_strict 通过；check_static 694/694。
- 2026-12-22 v4.117 str 标量特化分派：
  - `stage2/lower.mud` `__static_type_name` 识别 `K_STR` 实参为 `"str"`，
    有限标量约束包含 `str` 时直接调用也能分派到对应特化版本；
  - 新增 stage2 专属测试 `generic_str_specialize`
    （`pick<T: <int,float,str>>` 输出 1/2.5/hi）；
    v4 292 → **293**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,913,370 bytes）；compiler_strict 通过；check_static 692/692。
- 2026-12-22 v4.116 `?` 支持 Result/Option 类型别名：
  - parser 预扫描顶层 `type Name = Result<...>/Option<...>;` 别名映射；
    lambda 返回标注使用别名时，`expr?` 正确按 result/option 脱糖；
  - 新增 stage2 专属测试 `try_alias`（函数返回 `type Res = Result<int,str>`
    并用 `?`，输出 1/8/1）；
    v4 291 → **292**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,913,053 bytes）；compiler_strict 通过；check_static 692/692。
- 2026-12-22 v4.115 集合关系辅助：
  - `std/core/set` 新增 `is_subset(a,b)`、`is_superset(a,b)`、`equals(a,b)`；
  - 新增 stage2 专属测试 `set_relations`（输出 1/0/1/0/1）；
    v4 290 → **291**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,903,887 bytes）；compiler_strict 通过；check_static 692/692。
- 2026-12-22 v4.114 基准脚本使用 `NB_GC=0` 逃生口：
  - `tools/bench.py` 子进程默认 `NB_GC=0`（仅用于编译器基准对比）；
  - `tests/perf.py` 字符串性能程序与 bootstrap 计时子进程默认 `NB_GC=0`；
  - 普通生成程序/全量回归仍默认 GC 开启（`NB_GC` 未设为 0）；
  - `tests/perf.py --skip-bootstrap --repeats 1` 通过（三项 PASS）。
- 2026-12-22 v4.113 array/vec 谓词辅助 `any` / `all`：
  - `std/core/array` 与 `std/core/vec` 末尾各追加 `any(xs,pred)`、
    `all(xs,pred)`（旧函数行号不变）；
  - 新增 stage2 专属测试 `array_vec_any_all`（输出 1/1/0/1）；
    v4 289 → **290**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,903,887 bytes）；compiler_strict 通过；check_static 689/689。
- 2026-12-22 v4.112 GC 现代容器回收回归：
  - 新增 stage2 专属测试 `gc_modern_containers`：默认 GC + 32KB 阈值下
    循环创建 generic map（int 键）/ set / sort 临时数组，断言
    `gc.on()==1`、`gc.count()>0`、`gc.live()<4MB`；`NB_GC=stress` 手动
    运行通过；
    v4 288 → **289**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,898,234 bytes）；compiler_strict 通过；check_static 685/685。
- 2026-12-22 v4.111 命名类型集约束的泛型特化（单态化第四步）：
  - `stage2/lower.mud` 收集本模块 `type Name = <int,float,...>;` 命名类型集
    到 `__concept_dom`；显式泛型约束 `T: Numeric` 展开为具体标量特化域，
    复用 `__spec_make` 生成去装箱专用函数；
  - 新增 stage2 专属测试 `generic_concept_specialize`
    （`add<T: Numeric>` 的 int/float 调用输出 9/4）；
    v4 287 → **288**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,898,234 bytes）；compiler_strict 通过；check_static 685/685。
- 2026-12-22 v4.110 `std/core/vec` 函数式辅助：
  - 末尾追加 `map_vec/filter_vec/reduce_vec/for_each_vec`（旧函数行号不变）；
  - 新增 stage2 专属测试 `vec_functional`（输出 9/2/2/6）；
    v4 286 → **287**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,891,212 bytes）；compiler_strict 通过；check_static 685/685。
- 2026-12-22 v4.109 `std/core/array` 函数式辅助：
  - 末尾追加 `map_arr(xs, f)`、`filter(xs, pred)`、`reduce(xs, init, f)`、
    `for_each(xs, f)`（旧函数行号不变）；
  - 新增 stage2 专属测试 `array_functional`（输出 8/2/4/10/3）；
    v4 285 → **286**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,884,920 bytes）；compiler_strict 通过；check_static 681/681。
- 2026-12-22 v4.108 `std/core/map` 泛型键与 int 哈希：
  - `map<K,T>` 键类型从固定 `str` 泛化为 `K`；
  - `__hash_key`：int 键走乘法混合哈希，str 键保持 FNV-1a；其余键仍线性
    比较慢路径；`__insert_pos`/`__find` 支持 int/str 进哈希槽；
  - 新增 stage2 专属测试 `map_int_hash`（200 个 int 键增删查改输出
    1/200/0/102）；v4 284 → **285**（stage1b 213）；tests/run 140；
    bootstrap_new PASS（2,878,298 bytes）；compiler_strict 通过；
    check_static 677/677。
- 2026-12-22 v4.107 Result 补充组合子：
  - `std/core/result` 末尾追加 `to_array`、`contains`、`flatten`（旧函数
    行号不变）；
  - 新增 stage2 专属测试 `result_more`（输出 1/0/1/0/9）；
    v4 283 → **284**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,875,927 bytes）；compiler_strict 通过；check_static 671/671。
- 2026-12-22 v4.106 `sort.sorted_by` 改为稳定归并排序：
  - `std/core/sort` 自底向上归并排序（O(n log n)，稳定，不修改输入），
    `ints/strs/floats` 自动受益；
  - 新增 stage2 专属测试 `sort_merge`（输出 0/1/2/3/3/4/5/9）；
    v4 282 → **283**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,875,927 bytes）；compiler_strict 通过；check_static 671/671。
- 2026-12-22 v4.105 泛型 `set<T>`：
  - `std/core/set` 从仅字符串键升级为泛型 `map<T,int>` 封装；
    `new/add/has/remove/len/is_empty/keys/clear/clone/from_arr/union/
    intersect/difference` 都支持任意可比较键（如 int / str）；
  - 新增 stage2 专属测试 `set_generic`（int 集合 + str 集合输出 1/1/1/2/1/1）；
    v4 281 → **282**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,875,927 bytes）；compiler_strict 通过；check_static 671/671。
- 2026-12-22 v4.104 集合代数与 float 排序：
  - `std/core/set` 新增 `from_arr/union/intersect/difference`；
  - `std/core/sort` 新增 `floats` 升序；
  - 新增 stage2 专属测试 `set_algebra_sort_floats`（输出 3/1/1/1.5/3.5）；
    v4 280 → **281**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,875,927 bytes）；compiler_strict 通过；check_static 671/671。
- 2026-12-22 v4.103 单类型调用的显式泛型也生成特化（单态化第三步）：
  - 显式泛型的 `fn_pos` key 加 `g:` 前缀；typecheck 对这类调用即使只出现
    单一标量类型也写入 `auto_types`；
  - lower 对泛型 lambda 优先查 `g:` 前缀的 `auto_types` 特化域，因此
    `lmb<T>` 只被 `int` 调用一次也会生成去装箱专用函数；
  - 新增 stage2 专属测试 `generic_single_call_specialize`（42/30）；
    v4 279 → **280**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,875,927 bytes）；compiler_strict 通过；check_static 671/671。
- 2026-12-22 v4.102 无界显式泛型的调用点标量特化（单态化第二步）：
  - `stage2/typecheck.mud` 为参数/返回类型直接是标量或泛型变量的显式泛型
    lambda 注册 `fn_pos`，按调用点实参收集标量类型集到 `auto_types`；
  - `stage2/lower.mud` 对无显式标量约束的泛型参数回退使用 `auto_types`
    特化域，生成去装箱专用函数，递归复用现有 `__spec_make`/`__spec_target`；
  - 新增 stage2 专属测试 `generic_inferred_scalar_specialize`
    （`id2<int>/id2<float>/add2<int>/add2<float>` 输出 9/2.5/7/4）；
    v4 278 → **279**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,874,500 bytes）；compiler_strict 通过；check_static 671/671。
- 2026-12-22 v4.101 有限标量约束显式泛型的特化（单态化第一步）：
  - `stage2/lower.mud` `__lower_lambda` 识别显式泛型参数上的具体标量
    类型集约束（如 `lmb<T: <int,float>>`），把约束展开为特化域并复用现有
    `__spec_make` 生成专用函数（参数去装箱 int/float）；直接调用按实参静态
    类型分派到专用版本，无法静态判定时回退通用擦除版本；
  - 新增 stage2 专属测试 `generic_scalar_specialize`（add<int>/add<float>/
    id<int> 输出 5/6/7）；
  - v4 277 → **278**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,859,139 bytes）；compiler_strict 通过；check_static **671/671**。
- 2026-12-22 v4.100 标准库 `std/core/set`：
  - 字符串集合薄封装（map<str,int>，保留插入序）：`new/add/has/remove/
    len/is_empty/keys/clear/clone`；
  - `strict_std_stage2_clean` 导入清单加入 `std/core/set`；
  - 新增 stage2 专属测试 `set_module`（run_it 输出 1/0/1/2/1/1/1）；
    v4 276 → **277**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,850,347 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.99 GC 大对象回收回归：
  - 新增 stage2 专属测试 `gc_large_objects`：小阈值下反复分配 4096 元素
    数组（items BLOB > 8192 走直接 free 路径），断言默认开启/发生回收/
    live 上界；v4 275 → **276**（stage1b 213）；tests/run 140；
    bootstrap_new PASS（2,850,347 bytes）；compiler_strict 通过；
    check_static 659/659。
- 2026-12-22 v4.98 `string.compare` 与 `sort.strs`：
  - `std/core/string` 末尾追加 `compare(a,b)`（-1/0/1 字节字典序，旧函数
    行号不变）；
  - `std/core/sort` 新增 `strs(arr<str>)` 升序；
  - 新增 stage2 专属测试 `string_compare_sort`（run_it 输出 -1/0/1/a/b/c）；
    v4 274 → **275**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,850,347 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.97 标准库 `std/core/sort`：
  - 新增泛型排序模块：`sorted_by(xs, cmp)`（返回新数组、稳定插入排序、
    不修改输入）与 `ints(xs)`（int 数组升序）；
  - `strict_std_stage2_clean` 导入清单加入 `std/core/sort`，全 std 严格
    检查通过；
  - 新增 stage2 专属测试 `sort_module`（run_it 输出 3/2/1/1/3）；
    v4 273 → **274**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,850,347 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.96 `for` 支持 map / vec 迭代（静态语法不变）：
  - `for let k in m` 按插入序遍历 map 的键（str）；`for let x in v` 按序
    遍历 vec 元素；`runtime/nbrt_data.c` 的 `nb_iter_len`/`nb_iter_at`
    识别 map 形状（keys/vals/slots/size）与 vec 形状（blocks/size）；
  - `stage2/typecheck.mud` `__for` 支持 K_REC 的 map/vec 元素类型推导，
    其它 record 仍报 `type mismatch: for iterable (rec)`；
  - 新增 stage2 专属测试 `for_map_vec`（run_it 输出 a/b/10/20）；
    v4 272 → **273**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,850,347 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.95 GC 循环引用回收回归：
  - 新增 stage2 专属测试 `gc_cycle_reclaim`：默认 GC + 32KB 阈值下反复创建
    record 自环 + 字符串，断言 `gc.on()==1`、`gc.count()>0`、
    `gc.live()<1MB`；`NB_GC=stress` 手动验证通过；
    v4 271 → **272**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,842,985 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.94 静态语法冻结基线 Library Syntax 1.0：
  - 新增 `docs/syntax-freeze.md`，明确冻结的类型/泛型/表达式/保留字/标准库
    语法约定；此后只做兼容增量或硬 bug 修复，不再摇摆现有语法；
  - 新增 stage2 专属测试 `syntax_freeze_smoke`（组合泛型枚举/递归 alias/
    命名 concept/Result+Option/`?`/defer/UFCS/管道/export 类型）与
    `bad_defer_keyword`；v4 269 → **271**（stage1b 213）；tests/run 140；
    bootstrap_new PASS（2,842,985 bytes）；compiler_strict 通过；
    check_static 659/659。
- 2026-12-22 v4.93 GC 默认启用（从 arena 迁移到 GC 默认路径）：
  - `runtime/nbrt_gc.c`：`nbx_gc_on` 默认 1；`NB_GC` 未设置/为空时默认
    开启保守 mark-sweep；`NB_GC=0` / `off` 作为编译器/基准/排障逃生口；
    `NB_GC=<bytes>` 设阈值、`NB_GC=stress` 每次分配收集不变；
  - 生成程序 `main` 启动顺序保持 `nb_startup` → `nb_gc_set_stack_base` →
    `nb_gc_add_globals` → 模块初始化，保证默认开启时根注册完整；
  - 新增 stage2 专属测试 `gc_default_reclaim`（默认 `gc.on()==1`、小阈值
    下 `gc.count()>0` 且 `gc.live()<1MB`；run_it 输出 1/1/1）；
    v4 268 → **269**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,842,985 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.92 管道运算符 `|>`：
  - `x |> f` 脱糖为 `f(x)`，`x |> f(a)` 脱糖为 `f(x, a)`，可链式
    `x |> add(3) |> id<int>()`；低优先级、左结合；`|` 后跟 `>` 时按管道
    处理，普通按位或不变；
  - 新增 stage2 专属测试 `pipe_operator`（run_it 输出 8/12）；
    v4 267 → **268**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,842,985 bytes）；compiler_strict 通过；check_static 659/659。
- 2026-12-22 v4.91 泛型 UFCS 显式类型实参：
  - 支持 `x.f<int>(args...)` 脱糖为 `f<int>(x, args...)`；接收者非模块
    别名且 `f` 为顶层绑定；模块调用 `mod.f<int>(...)` 保持原样；
  - 新增 stage2 专属测试 `ufcs_generic`（run_it 输出 5/12）；
    v4 266 → **267**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,837,817 bytes）；compiler_strict 通过；check_static 658/658。
- 2026-12-22 v4.90 `?` 错误传播运算符：
  - parser 级脱糖（不改 typecheck/lower）：在外层函数返回 `Result<...>` /
    `Option<...>` 时，`expr?` 求值后若为 Err/None 则提前返回对应错误/空值，
    否则读取 `value`；支持 Result 与 Option，要求外层 lambda 有
    `Result`/`Option` 返回标注，否则报
    `'?' requires the enclosing function to return Result or Option`；
  - 与 `defer` 交互：`?` 早返回前按块作用域 LIFO 执行 defer；生成的字段
    访问使用合成列号避免 field_types 位置冲突；
  - 新增 stage2 专属测试 `try_operator`（run_it 输出 cleanup×2/1/11/1/bad/6/0）
    与 `bad_try_annotation`；v4 264 → **266**（stage1b 213）；tests/run 140；
    bootstrap_new PASS（2,836,638 bytes）；compiler_strict 通过；
    check_static 658/658。
- 2026-12-22 v4.89 `defer` 作用域清理糖：
  - parser 级脱糖，块作用域 LIFO：`defer expr;` 在当前块正常结束、
    `return`、`break`/`continue` 离开块前执行；支持循环体内每次迭代、
    `if` 内提前返回触发外层块 defer；块尾值表达式先求值存临时再执行
    defer 并保持块值；
  - `defer` 成为保留字（不能在表达式/绑定名中使用）；顶层 `defer` 报
    `defer is only allowed inside a block`；AST 中不新增节点，脱糖为普通
    Let/ExprStmt/Return；
  - 新增 stage2 专属测试 `defer_scope`（run_it 输出 body/bye/7/outer/3/
    loop/loop/brk）与 `bad_defer_outside`；v4 262 → **264**（stage1b 213）；
    tests/run 140；bootstrap_new PASS（2,810,862 bytes）；compiler_strict
    通过；check_static 657/657。
- 2026-12-22 v4.88 UFCS 方法调用糖：
  - 语法糖：若 `f` 是本模块顶层绑定/函数，且接收者不是 import 模块别名，
    则 `x.f(args...)` 在解析期脱糖为 `f(x, args...)`；
  - parser 新增顶层 `let/var` 名与 import 别名预扫描（`__scan_ufcs` /
    `__ufcs_names` / `__ufcs_modules`）；`io.say(...)` 等模块调用保持原样；
    解析后的 AST 为普通 Call，不改变 typecheck/lower/codegen；
  - 新增 stage2 专属测试 `ufcs_method`（run_it 输出 8/ok）；
    v4 261 → **262**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,782,383 bytes）；compiler_strict 通过；check_static 655/655。
- 2026-12-22 v4.87 枚举 `match` 标签匹配与穷尽性检查：
  - `match e { 0 -> ..., 1 -> ..., _ -> ... }` 中整数字面量模式匹配枚举变体
    标签（隐式字段 `k`）；typecheck 校验 tag 属于枚举并在无 `_` 时检查所有
    变体均已覆盖，缺失报 `non-exhaustive enum match (missing tag N)`；非法
    模式报错；
  - 运行时 `nb_match_int` 兼容枚举 record 的首字段 `k`（`nbrt_value.c`），
    lower 无需改动；
  - 新增 stage2 专属测试 `enum_match`（run_it 输出 20/30）与
    `bad_enum_match_exhaustive`；v4 259 → **261**（stage1b 213）；
    tests/run 140；bootstrap_new PASS（2,771,175 bytes）；compiler_strict
    通过；check_static 654/654。
- 2026-12-22 v4.86 Result `map_or` / `map_or_else`：
  - `stage2/std/core/result.mud` 新增 `map_or(r, default, f)` 与
    `map_or_else(r, on_err, f)`；
  - 新增 stage2 专属测试 `result_map_or`（run_it 输出 6/7/9）；
    v4 258 → **259**（stage1b 213）；无编译器源码改动；tests/v4 stage2
    259 passed；tests/run 140；check_static 654/654。
- 2026-12-22 v4.85 Result / Option 互转：
  - `stage2/std/core/result.mud` 导入 `std/core/option`，新增
    `to_option(Result<T,E>) -> Option<T>` 与
    `from_option(Option<T>, E) -> Result<T,E>`；
  - 新增 stage2 专属测试 `result_option`（run_it 输出 4/4）；
    v4 257 → **258**（stage1b 213）；无编译器源码改动；tests/v4 stage2
    258 passed；tests/run 140；check_static 654/654。
- 2026-12-22 v4.84 Result `unwrap` / `expect` / `unwrap_err`：
  - `stage2/std/core/result.mud` 绑定 `panic = c_bind_func("nb_panic", ...)`
    并新增 `unwrap`（Err panic）、`expect`（Err panic 自定义消息）、
    `unwrap_err`（Ok panic）；失败分支用 `panic(...)<T>` cast 保证返回类型；
  - 新增 stage2 专属测试 `result_unwrap`（run_it 输出 3/3/e）；
    v4 256 → **257**（stage1b 213）；无编译器源码改动；tests/v4 stage2
    257 passed；tests/run 140；check_static 654/654。
- 2026-12-22 v4.83 命名类型集约束（concept）：
  - 语法：`type Numeric = <int, float>;`；随后可在显式泛型和泛型类型声明中
    使用 `T: Numeric`（替代重复写 `<int,float>`）；
  - parser 支持 `type Name = <typeset>;`（`-ast` 输出保持 `<...>` 形式），
    泛型参数约束 `:` 后既支持 `<...>` 也支持单个具名约束；
  - typecheck 新增 `__concept_mask`，预扫描概念定义并映射为 kind mask；
    `__bound_mask` 解析具名概念，lambda 泛型与泛型别名/枚举/newtype 均生效；
  - 新增 stage2 专属测试 `concept_type_set` / `bad_concept_type_set`；
    v4 254 → **256**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,761,609 bytes）；compiler_strict 通过；check_static 654/654。
- 2026-12-22 v4.82 Result `or_else` / `or_with`：
  - `stage2/std/core/result.mud` 追加 `or_else(r, f)`（Err 时用错误值调用 f
    得到新 Result）与 `or_with(r, other)`（Err 时回退到 other）；
  - 新增 stage2 专属测试 `result_or`（run_it 输出 7/5）；v4 253 → **254**
    （stage1b 213）；本轮无编译器源码改动；tests/v4 stage2 254 passed；
    tests/run 140；check_static 654/654。
- 2026-12-22 v4.81 newtype 数值运算与比较：
  - 同一种数值/字符串底层 newtype 支持 `+ - * /`、一元 `-`、`== != is is not`
    及 `< <= > >=` 比较（如 `UserId + UserId -> UserId`、`a == 3<UserId>`）；
  - 不同 newtype 或 newtype 与底层类型混用仍报 type mismatch；运算结果保持
    名义类型；运行时值仍为底层 NbVal；
  - 新增 stage2 专属测试 `newtype_ops`（run_it 输出 -6/1）与
    `bad_newtype_mix`；v4 251 → **253**（stage1b 213）；tests/run 140；
    bootstrap_new PASS（2,754,268 bytes）；compiler_strict 通过；
    check_static 654/654。
- 2026-12-22 v4.80 Result 组合子：
  - `stage2/std/core/result.mud` 追加 `unwrap_or_else`、`map`、`map_err`、
    `and_then`，基于泛型枚举/泛型函数/函数类型参数实现；
  - 新增 stage2 专属测试 `result_combinators`（run_it 输出 v=5/7/ok/11）；
    v4 250 → **251**（stage1b 213）；
  - 本轮无编译器源码改动；`tests/v4/run.py stage2/bin/nblc1.exe` 251 passed；
    tests/run 140；check_static 654/654。
- 2026-12-22 v4.79 标准库 `std/core/result`（泛型 Result<T,E>）：
  - 新增 `stage2/std/core/result.mud`：泛型 `enum Result<T,E> { Ok = 0 { value:T },
    Err = 1 { error:E } }` 与 `ok/err/is_ok/is_err/unwrap_or`；
    支持任意 `Result<int,str>` 等实例、隐式类型实参推断与显式 `<int,str>`；
  - typecheck 修复泛型函数返回泛型枚举时的字段实例化：
    `__subst_type` 支持 K_ENUM/K_REC（保留变体 tag），`__unify_d` 对
    K_ENUM↔K_ENUM 按相同 tag 递归统一变体 record 字段，使未标注类型实参的
    `result.ok(5)` 等调用能正确推断；
  - `strict_std_stage2_clean` 增加 result 导入；新增 stage2 专属测试
    `result_std`（实际运行输出 1/0/5/9）；v4 249 → **250**（stage1b 213）；
    tests/run 140；bootstrap_new PASS（2,746,075 bytes）；compiler_strict
    通过；check_static 654/654。
- 2026-12-22 v4.78 导出名单允许类型声明：
  - `export Point, make;` 可包含顶层 `type`/`enum` 声明名；类型名通过
    export 校验但不进入运行时模块记录/代码导出字段（避免把类型当值导出）；
  - `stage2/modules.mud` 扫描顶层 type/enum 名到 `type_names`，export 校验
    接受 top_bindings 或 type_names，写回 `info.exports` 前过滤类型名；
  - 新增 stage2 专属测试 `export_type` / `bad_export_type`；
    v4 247 → **249**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,740,840 bytes）；compiler_strict 通过；check_static 654/654。
- 2026-12-22 v4.77 递归非泛型类型别名：
  - 非泛型别名也注册到 `__galias_cache`（params=[]），复用占位 K_REC
    机制，支持 `type Node = record[value: int, next: Node?];` 这类递归
    record 别名；此前非泛型别名在自身定义尚未登记时会退化成类型变量；
  - 新增 stage2 专属测试 `recursive_alias`；v4 246 → **247**
    （stage1b 213）；tests/run 140；bootstrap_new PASS（2,737,149 bytes）；
    compiler_strict 通过；check_static 654/654。
- 2026-12-22 v4.76 泛型类型声明约束（别名/枚举/newtype）：
  - 语法统一支持类型参数约束：
    `type NumPair<A, B: <int,float>> = record[a: A, b: B];`、
    `type NumBox<T: <int,float>> = new record[value: T];`、
    `enum MaybeNum<T: <int,float>> { ... }`；
  - AST `TypeAlias` / `EnumDecl` 新增 `param_bounds`；parser 保存类型参数约束；
  - typecheck 新增 `__check_type_bounds`，泛型别名/枚举/newtype 实例化时检查
    类型实参 kind mask 是否满足约束，违反则报
    `type mismatch: type argument N violates generic bound`；
  - 新增 stage2 专属测试 `generic_type_bounds` / `bad_generic_type_bounds`
    以及枚举/newtype 约束失败回归 `bad_generic_enum_bound` /
    `bad_generic_newtype_bound`；v4 242 → **246**（stage1b 213）；
    tests/run 140；bootstrap_new PASS（2,737,849 bytes）；compiler_strict
    通过；check_static 654/654。
- 2026-12-22 v4.75 泛型 newtype：
  - 语法：`type Box<T> = new record[value: T];`；使用时 `Box<int>` 与
    `Box<str>` 是不同名义 newtype，需显式 cast 构造/解包；
  - typecheck 新增 `__gnew_cache` / `__gnew_inst`；按别名名+实参类型 id 缓存
    K_NEWTYPE 实例，实例化时在类型参数作用域解析底层类型；
  - parser 的类型预扫描 `__scan_type` 支持命名类型带 `<...>` 实参，使
    `expr<Box<int>>` 等 newtype cast 能正确识别（不再误判为比较）；
  - 新增 stage2 专属测试 `generic_newtype` / `bad_generic_newtype`；
    v4 240 → **242**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,732,112 bytes）；compiler_strict 通过；check_static 653/653。
- 2026-12-22 v4.74 newtype 名义新类型：
  - 语法：`type UserId = new int;`；构造/解包用显式转换：
    `let u<UserId> = 5<UserId>; let n<int> = u<int>;`；
  - AST `Node.TypeAlias` 新增 `is_new`；parser 解析/格式化 `new`；
  - typecheck 新增 `K_NEWTYPE` 类型节点与 `__newtype_cache`；newtype 与底层
    类型/其他 newtype 不兼容（赋值需显式 cast）；cast 到 newtype 检查源类型
    与底层类型兼容，cast 到内置类型时自动解包 newtype 底层；`__compat`/
    `__join` 支持名义类型；运行时与底层表示一致（擦除为 NbVal）；
  - 新增 stage2 专属测试 `newtype_basic` / `bad_newtype_assign` /
    `bad_newtype_cast`；v4 237 → **240**（stage1b 213）；tests/run 140；
    bootstrap_new PASS（2,723,030 bytes）；compiler_strict 通过；
    check_static 653/653。
- 2026-12-22 v4.73 递归泛型别名与实参实例缓存：
  - typecheck 新增 `__galias_inst<map<str,int>>`，按别名名+实参类型 id 序列
    缓存实例；泛型别名 body 为 `record[...]` 时先创建占位 K_REC 节点并写入
    缓存，再解析字段并回填，支持递归泛型别名
    `type List<T> = record[value: T, next: List<T>?];`；
  - 新增 stage2 专属测试 `recursive_generic_alias`；v4 236 → **237**
    （stage1b 213）；tests/run 140；bootstrap_new PASS（2,712,152 bytes）；
    compiler_strict 通过；check_static 652/652。
- 2026-12-22 v4.72 递归泛型枚举与实例缓存：
  - typecheck 新增 `__genum_inst<map<str,int>>`，按枚举名 + 实参类型 id 序列
    缓存实例化结果；首次实例化先创建占位 K_ENUM 节点并登记缓存，再实例化
    变体，使递归引用 `Tree<T>` 在字段中命中占位节点，支持
    `enum Tree<T> { Leaf = 0 { value:T }, Branch = 1 { left:Tree<T>, right:Tree<T> } }`；
  - 新增 stage2 专属测试 `recursive_generic_enum`；v4 235 → **236**
    （stage1b 213）；tests/run 140；bootstrap_new PASS（2,704,559 bytes）；
    compiler_strict 通过；check_static 652/652。
- 2026-12-22 v4.71 泛型枚举声明：
  - 语法：`enum Maybe<T> { None = 0 { }, Some = 1 { value: T } }`；
    使用时标注为 `Maybe<int>` / `Maybe<str>`；
  - AST `Node.EnumDecl` 新增 `params: arr<str>`；parser 解析枚举名后可选
    `<...>` 泛型参数并在 `-ast` 中保留输出；
  - typecheck 新增 `__genum_cache` 别名模板（params + variants），在
    `__ann_type_base` 解析 `Maybe<...>` 时求值实参、压入 `__tparam_active`
    并实例化每个变体 record 形状与 tag；变体标签收窄可正常访问实例化字段；
  - 新增 stage2 专属测试 `generic_enum` / `bad_generic_enum`；
    v4 233 → **235**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,701,880 bytes）；compiler_strict 通过；check_static 652/652。
- 2026-12-22 v4.70 泛型类型别名：
  - 语法：`type Pair<A, B> = record[first: A, second: B];` /
    `type Box<T> = Option<T>;`；类型标注支持 `Pair<int, str>` 等
    带类型实参的命名类型；非泛型别名仍写 `type IntPair = Pair<int, str>;`；
  - AST `Node.TypeAlias` 新增 `params: arr<str>`；parser 解析类型名后的
    `<...>` 实参并在 `-ast` 中保留输出；
  - typecheck 新增 `__galias_cache`（别名模板 params/body），解析泛型别名
    时把实参求值后压入 `__tparam_active` 并递归解析 body，支持别名间组合
    及显式泛型 lambda 中的别名类型；
  - 新增 stage2 专属测试 `generic_type_alias` / `bad_generic_type_alias`；
    v4 231 → **233**（stage1b 213）；tests/run 140；bootstrap_new PASS
    （2,691,799 bytes）；compiler_strict 通过；check_static 652/652。
- 2026-12-22 v4.69 显式泛型调用类型实参：
  - 语法：`f<int>(x)` / `first<str, int>("a", 2)`；调用表达式 AST `Call`
    新增 `type_args: arr<NodeType>`，`-ast` 输出保留 `<...>`；
  - parser 在后缀 `<` 处优先识别“类型实参列表后紧跟 `(`”为泛型调用，
    否则仍按原有 cast 规则解析；普通调用 `type_args=[]`；
  - typecheck：显式类型实参数量须匹配泛型参数数量；实参类型经 `__ann_type`
    解析后检查是否满足泛型变量 mask 约束，并用实际类型直接实例化参数/
    返回类型，从而 `id<int>("s")` 报 arg 类型错误；非泛型函数带类型实参报错；
  - 新增 stage2 专属测试 `explicit_call_type_args` /
    `bad_explicit_call_type_arg`；v4 229 → **231**（stage1b 213）；
    tests/run 140；bootstrap_new PASS（2,683,466 bytes）；compiler_strict
    通过；check_static 652/652。
- 2026-12-22 v4.68 顶层类型别名 `type`：
  - 语法：`type Name = Type;`（顶层，名称以大写字母开头）；支持别名指向
    `arr<T>`、`record[...]`、`Option<T>`、其他别名/类型等；静态擦除，无运行时
    表示；
  - AST 新增 `K_TYPE_ALIAS = 41` / `Node.TypeAlias`；parser 解析/格式化
    `type Name = Type;`，typecheck 在模块预声明前按源码顺序注册到
    `__alias_cache`，lower 跳过，`-ast` 输出保留；
  - 新增 stage2 专属 v4 测试 `type_alias` / `bad_type_alias`；v4 227 → **229**
    （stage1b 213）；tests/run 140；bootstrap_new PASS（2,673,857 bytes）；
    compiler_strict 通过；check_static 651/651。
- 2026-12-22 v4.67 显式泛型约束类型集：
  - 语法：`lmb<T: <int,float>>(let a<T>, let b<T>)<T> { ... }`；约束写在
    显式泛型参数后，类型集使用已有 `<T1,T2,...>` 语法（嵌套 `>>` 由解析器
    拆分）；AST `Node.Lambda` 新增 `generic_bounds: arr<arr<NodeType>>`；
  - `stage2/typecheck.mud`：`__bound_mask` 将约束类型集映射为 kind 掩码，
    在 `__make_sig` 创建显式泛型变量时写入其 mask；调用点实例化复制该
    mask，约束失配（如 `add("a","b")` 用于 `<int,float>`）报 type mismatch；
  - `stage2/parser.mud` `-ast` 格式化保留泛型约束输出；
  - 新增 stage2 专属 v4 测试 `explicit_generic_bounds` /
    `bad_explicit_generic_bound_arg`；v4 225 → **227**（stage1b 213）；
    tests/run 140；bootstrap_new PASS（2,666,471 bytes）；compiler_strict
    通过；check_static 650/650。
- 2026-12-22 v4.66 stage2 默认严格覆盖 std：
  - `stage2/nblc.mud` 默认 `strict = 2`（含 `std/` 模块），`--strict` 同样
    置 2；`--loose` 置 0；默认严格检查现在覆盖入口模块、所有非 std 模块和
    `std/core` 全部模块；
  - 验证：bootstrap_new PASS fixpoint（2,654,989 bytes）；tests/run 140、
    tests/v4 stage2 225（stage1b 213）；compiler_strict 与
    strict_std_stage2_clean 通过；check_static 649/649。
- 2026-12-22 v4.65 显式泛型参数第一版（stage2）：
  - 语法：`lmb<T, U>(let x<T>, let y<U>)<T> { ... }`；`<T,...>`
    只能出现在 `lmb` 后、参数列表前，AST `Lambda` 新增 `generics: arr<str>`；
    `-ast` 无泛型时保持 `lmb (` 原格式；
  - `stage2/typecheck.mud`：新增 `__tparam_cache` / `__tparam_active` /
    `__fn_generics`，显式泛型参数按 lambda 位置作用域创建独立 poly 类型变量，
    `__ann_type_base` 优先解析当前泛型作用域；泛型体检查会把操作约束记录到
    类型变量 mask；`__call` 对显式泛型函数按调用点新鲜实例化参数/返回类型
    （`__subst_type`），并复制泛型变量上的 mask 约束，避免 `id("s")` 赋给
    `int` 或 `plus("s")` 漏检；
  - 新增 v4 测试 `explicit_generics`、`bad_explicit_generic_arg`、
    `bad_explicit_generic_op`（stage2 专属）；v4 222 → **225**
    （stage1b 213 + stage2 专属 12）；tests/run 140；
    bootstrap_new PASS（2,654,989 bytes）；compiler_strict 通过；
    check_static 649/649。
- 2026-12-22 v4.64 stage2 默认严格静态检查：
  - `stage2/nblc.mud` 默认 `strict = 1`（非 std 模块默认严格检查），
    增加隐藏 `--loose` 开关供 legacy/显式宽松模式使用；`--strict` /
    `--strict-std` 语义保持不变，`-h` 输出不变；
  - `stage2/typecheck.mud` 修复严格未解析误报：option 分支临时类型变量不再
    无条件分配孤立 `__var`（仅在非 `K_OPTION` 回退时创建），`__for` 仅在
    非 arr/str 回退时创建 elem 变量，`option.flatten` 对未解析内层返回
    `Option<n.a>` 不再丢弃为孤立变量；有限类型集 `<int,float>` 的算术
    运算在 poly 操作数上直接返回该 poly 类型，避免 `add<int,float>` 类
    函数在严格模式下报 unresolved；
  - `tests/run.py`：stage2 legacy 用例显式传 `--loose` 保持旧宽松语义；
    `tests/v4/run.py` 的 option_combinators 补齐 lambda 标注，并新增
    stage2 专属 `default_strict_bad` / `default_strict_loose` 回归；
  - v4 220 → **222**（stage1b 213 + stage2 专属 9）；tests/run 140；
    bootstrap_new PASS（2,624,136 bytes）；check_static 646/646 (100%)。
- 2026-12-22 v4.63 compiler_strict 回归：
  - `tests/v4/run.py` stage2 专属块新增 `compiler_strict`：调用当前
    stage2 编译器对 `stage2/nblc.mud` 全源码执行 `--strict -c` 并要求
    rc=0，锁定编译器自身严格静态状态；
  - v4 219 → **220**（stage1b 213 + stage2 专属 7）；docs 计数同步。
- 2026-12-22 v4.62 stage2 编译器全部模块通过严格静态检查：
  - `stage2/typecheck.mud` / `stage2/lower.mud` 所有 AST/Type/记录参数补齐
    精确类型（Node/NodeType/变体记录/Ctx/Frame/Module），分派改为直接
    `node.k == ast.K_*` 标签收窄，nullable 字段改用局部变量收窄；删除最后一个
    动态 `nb_field` helper；
  - `stage2/lower.mud` 的 `__scan_escape` 反射遍历替换为静态 Node 递归，
    删除 record/type std 依赖；`stage2/parser` / `modules` / `emit_c` 已在前
    一批迁移；
  - 整个 stage2 编译器 `nblc stage2/nblc.mud -I stage2 --strict -c` 通过
    （rc=0），源码不再包含动态字段/反射调用；check_static 646/646；
  - bootstrap_new PASS（2,621,679 bytes）；stage1b seed SAME:0；
    tests/run 140、v4 219（stage1b 213）通过。
- 2026-12-22 v4.61 AST Node 枚举与 parser/modules/emit_c 严格静态化：
  - `stage2/ast.mud` 新增递归 `NodeType` 与 `Node` 枚举（40 个 AST 变体，
    字段使用 Node/NodeType 递归类型）；stage2/stage1b enum 注册改为先占位
    后回填以支持递归类型，并补充 enum↔enum 兼容/宽松方向与 nullable
    narrowing 同步；
  - `stage2/parser.mud`：解析函数/构造器改用 Node/NodeType 返回与参数类型，
    删除动态 `nb_field`/`nb_set_field` helper，format 函数与全部参数补齐
    标注，parser 通过 `--strict`；
  - `stage2/modules.mud`：用静态 Node 递归 walker 替换反射
    `rec.keys/type.type_of/rec.field` 遍历，validate_module 参数完整类型化，
    删除 rec/type import；modules 通过 `--strict`；
  - `stage2/emit_c.mud`：`__emit_typed_export` 用 Node 枚举收窄，移除动态
    字段 helper，order 参数标注 Module 数组；emit_c 通过 `--strict`；
  - Module.ast statements 改为 `arr<Node>`；bootstrap_new PASS
    （2,680,393 bytes）；stage1b seed 重新封存 SAME:0；tests/run 140、
    v4 219（stage1b 213 + stage2 专属 6）通过；check_static 644/644。
- 2026-12-22 v4.60 stage1b 同步 enum 支持：
  - `stage1b/parser.mud` 支持顶层 `enum` 声明（字符串 AST kind `EnumDecl`），
    `stage1b/lower.mud` 忽略声明；`stage1b/typecheck.mud` 同步 enum 别名
    缓存、常量标签解析、兼容/统一/并集/字段访问及 `.k == 常量` 标签收窄，
    AST 节点 kind 使用字符串适配；
  - stage1b seed 重新封存 SAME:0；bootstrap_new PASS（2,680,142 bytes）；
    stage1b 编译 enum 示例输出 12/25；tests/run stage1b 140、v4 stage1b 213
    通过。
- 2026-12-22 v4.59 stage2 标签联合 enum 与标签收窄：
  - 新增顶层 `enum Name { Variant = tag { field: Type, ... }, ... }` 声明与
    对应的 AST 节点/解析器支持；变体运行时为带隐式 `k: int` 字段的 record；
    record 字面量通过可静态求值的 `k` 常量匹配变体并赋值给 enum 类型；
  - stage2 typechecker 新增 `K_ENUM` 并集类型、enum↔record 兼容/统一、变体
    子集联合、共有字段访问，以及 `if s.k == 常量` / `!=`、`and`/`or` 组合
    条件的标签收窄和早退补集收窄；`__record` 跟踪常量 tag；新增模块常量
    缓存解析 `ast.K_*` 等标签常量；
  - 新增 stage2 专属测试 `enum_tag_narrow`、`bad_enum_field`、
    `bad_enum_ctor_mismatch`；v4 216 → **219**（stage1b 213 + stage2 专属 6）；
    bootstrap_new PASS（2,680,142 bytes）；check_static 643/643 (100%)；
    tests/run 140 通过；stage1b seed 未变。
- 2026-12-22 v4.58 stage2 parser/emit_c 全部静态标注（覆盖率 100%）：
  - record 类型兼容/统一支持结构前缀子类型：较短 record 形状与共享同前缀
    字段的较长 record 形状兼容，统一为较短形状；parser 表达式链/语句函数
    用宽 `record[k:int]` 节点类型返回，具体 AST 节点通过前缀兼容赋值；
  - `stage2/parser.mud` 剩余 11 个 `__parse_*` 函数与
    `stage2/emit_c.mud::__emit_typed_export` 全部完成标注，异构 AST 字段
    使用动态 `nb_field`/`nb_set_field` helper 访问；
  - 注解覆盖率 621/633 → **633/633 (100%)**；bootstrap_new PASS
    （2,578,882 bytes）；stage1b seed 重新封存 SAME:0；tests/run 140、
    v4 216（stage1b 213 + stage2 专属 3）通过。
- 2026-12-22 v4.57 stage2 std/core 全静态与隐式泛型类型变量：
  - parser 接受大写标识符作为泛型类型变量，stage2 typechecker 以模块级
    poly 类型变量（缓存）解析类型标注，typechecker 支持 Option 与运行时
    record 形状兼容、Option `.has/.value` 字段静态访问，以及分支 join 对
    Option/record 和 var 的处理；
  - `stage2/std/core/option.mud`、`vec.mud`、`map.mud` 全部函数改为静态
    泛型标注（Vec<T>/Map<str,T>/Option<T>/fn(...) 标注）；std/core 全部
    10 个模块在 stage2 `--strict-std` 下通过；
  - `stage1b/parser.mud` / `stage1b/typecheck.mud` 同步最小泛型解析与
    Option 兼容支持以自举 stage2，stage1b std 保持冻结旧动态实现以兼容
    冻结回归；
  - 注解覆盖率 536/630 → **621/633 (98.1%)**（仅剩 parser 11 与 emit_c 1）；
    bootstrap_new PASS（2,575,378 bytes）；stage1b seed 重新封存 SAME:0；
    tests/run 140、v4 216（stage1b 213 + stage2 3）、stage0 136+2skip 通过。
- 2026-12-21 v4.56 修复表达式语句丢弃有副作用原子表达式：`stage1b/lower.mud`
  与 `stage2/lower.mud` 增加 `__needs_eval`，表达式语句位置的非纯原子
  （`nbx_to_int_i`/`nbx_cast_*`/`nbx_sget` 等）也生成 `(void)` 求值，保留
  panic/副作用；新增 `panic_to_int_range` 运行期回归；stage1b seed 重新封存
  SAME:0；bootstrap_new PASS（2,557,855 bytes）；v4 216 项
  （stage1b 213 + stage2 专属 3），tests/run 140 通过。
- 2026-12-21 v4.55 stage2 可空引用收窄：`stage2/typecheck.mud` 新增
  `__set_var_type`，在 `if r is null` / `is not null` 分支及提前 return/break/continue 后
  对可空局部变量做流敏感收窄，支持 `if r is null { return -1 }; r.a` 与
  `if r is null { ... } else { r.a }`；stage2 专属新增 `nullable_narrowing`
  回归；v4 215 项（stage1b 212 + stage2 专属 3），注解覆盖率 536/630
  （85.1%），bootstrap_new PASS（2,554,660 bytes），tests/run 140 通过。
- 2026-12-21 v4.54 回归与诊断补齐：补齐 typecheck 多行诊断的 `__tk_name`
  类型名还原；新增可空 record 返回/参数、float→int 越界/NaN cast panic、
  parse_int 非法/溢出 panic、array 全 API、Option/vec panic 回归；
  gc_stress 扩展覆盖双占位符 format、map 删除重插与跨块 vec；记录可空引用
  `is null` 流敏感收窄缺口与 vec.get/set runtime 直绑负收益回退实验；
  v4 回归 205 项（stage1b 204 + stage2 专属 strict-std 检查 1），tests/run
  140、stage0 136+2skip、bootstrap_new PASS（2,540,510 bytes），注解覆盖率
  535/629（85.1%）。
- 2026-12-21 v4.53 typecheck 类型节点整数化：`stage2/typecheck.mud` 的
  `Node.kind` 从字符串改为整数编码（K_VAR..K_NULLABLE），类型比较免字符串
  比较，诊断经 `__tk_name` 还原；注解覆盖率 535/629（85.1%），stage2 自举
  产物为 2,540,510 字节（整数化后较旧的 2,553,469 缩小 12,959），bootstrap_new PASS、tests/run 140、v4 200/199
  （stage1b/stage2）通过。
- 2026-12-21 v4.52 自举构建与容器回归补强：`tests/bootstrap_new.py` 的
  stage2 构建改为 `-O3 -flto`；`vec.push` 跨块扩容直接重建块数组/按需分配新块；
  map remove/remove_opt/clone/extend/values、Option 组合子（含注解静态
  类型）、vec/array 全 API、字符串相等/format 转义边界与 Option/vec panic 回归补齐；v4 回归增至
  205 项（stage1b 204 + stage2 专属 strict-std 检查 1）、tests/run 140、
  stage0 136+2skip、bootstrap_new PASS，注解覆盖率 534/628（85.0%），
  自编译约 stage0 的 22%。
- 2026-12-21 v4.51 runtime 热路径与回归：`nb_format_values` 单占位符/零拷贝
  快路径、`nb_vec_push` 快路径内联到 `nbrt.h`、map 哈希/查找循环局部化与
  `__hashed` 内联；`string`/`io`/`fs` 通过 `--strict-std`（剩余 vec/option
  泛型）；注解覆盖率 534/628（85.0%）；v4 回归增至 186 项（新增 format
  单占位符/错误语义、int 转换边界、大表 map、跨多块 vec 扩容），
  tests/run 140、stage0 136+2skip、bootstrap_new PASS，seed SAME:0。
- 2026-12-21 v4.50 严格 std 与 format 运行时化：`io.say/print` 有限类型
  集合参数、`string.format` 改 runtime `nb_format_values`（string/io 通过
  `--strict-std`）、有限类型集合参数/多返回类型变量多态化；parser 关键字
  首字节整数分派；注解覆盖率 534/628（85.0%）；v4 回归 183 项（新增
  format 错误语义回归），tests/run 140、stage0 136+2skip、bootstrap_new
  PASS，seed SAME:0，自编译约 stage0 的 22%。
- 2026-12-21 v4.49 stage2 表示静态化与热路径收尾：AST 节点 `k` 改为
  `stage2/ast.mud` 整数枚举（`-ast` 输出不变），注解覆盖率 534/632（84.5%）；
  runtime `nbx_int_arg/nbx_float_arg/nbx_str_arg` 内联、`nb_call` 非函数错误
  冷路径、`nb_field_c/nbx_field_index` 去掉冗余 shape 空检查；stage2 自举加
  `-flto`；tests/run 140、v4 179（两种编译器）、stage0 136+2skip 均通过，
  seed SAME:0，自编译对 stage0 min/median 23–24%。
- 2026-12-21 v4.48 runtime 热路径二轮：字段/下标读取、`nb_eq`、位运算
  与算术 int 快路径、`nb_has_field`/`nb_arity`/arena bump 内联；stage2
  Token.kind 内部整数化（`-tokens` 输出不变）、stage2 std/lexer 常数除法
  移位化；v4 回归 179 项（stage1b/stage2 各自 std）、tests/run 140 项、
  seed SAME:0，自编译约 stage0 的 24–25%。
- 2026-12-21 v4.47 stage2 静态化与性能推进：stage2 编译器全模块注解覆盖
  534/632（84.5%），`string`/`io`/`fs` 已全量注解；`tests/v4` 在 stage2
  编译器下链接 `stage2/std`；runtime 热路径优化（字段/下标读取、`nb_eq`、
  字符串 format、`nb_arity` 内联）后自编译耗时约 stage0 的 22–23%，
  guardrail 通过；v4 回归 179 项、tests/run 140 项、seed SAME:0。
- 2026-12-20 v4.46 回归补齐：GC array 覆盖 unique；v4 回归 176 项。
- 2026-12-20 v4.45 增量：array 增补 `unique`；v4 回归 176 项。
- 2026-12-20 v4.44 增量：vec 增补 `unique`；v4 回归 176 项。
- 2026-12-20 v4.43 回归补齐：空向量 sum/product；v4 回归 175 项。
- 2026-12-20 v4.42 增量：vec 增补 `product`；v4 回归 175 项。
- 2026-12-20 v4.41 增量：array 增补 `product`；v4 回归 174 项。
- 2026-12-20 v4.40 增量：fs 增补 `rename_file`；v4 回归 174 项。
- 2026-12-20 v4.39 回归确认：stage1b 140 passed、v4 174 passed、stage0
  136 passed + 2 skipped、seed SAME:0。
- 2026-12-20 v4.38 回归补齐：GC 下覆盖 vec/map clone/concat；v4 174 项。
- 2026-12-20 v4.37 增量：vec 增补 `find_opt/find_last_opt`；v4 回归 174 项。
- 2026-12-20 v4.36 回归补齐：GC array 覆盖 concat/sorted/reversed；v4 173 项。
- 2026-12-20 v4.35 增量：array 增补 `reversed`；v4 回归 173 项。
- 2026-12-20 v4.34 增量：array 增补 `sorted`；v4 回归 173 项。
- 2026-12-20 v4.33 增量：fs 增补 `write_lines`；v4 回归 172 项。
- 2026-12-20 v4.32 增量：fs 增补 `read_lines`；v4 回归 172 项。
- 2026-12-20 v4.31 增量：vec 增补 `concat`；v4 回归 172 项。
- 2026-12-20 v4.30 增量：array 增补 `concat`；v4 回归 171 项。
- 2026-12-20 v4.29 回归补齐：min/slice 空与越界 panic；v4 回归 171 项。
- 2026-12-20 v4.28 增量：vec 增补 `clone`；v4 回归 168 项。
- 2026-12-20 v4.27 增量：map 增补 `clone`；v4 回归 167 项。
- 2026-12-20 v4.26 增量：string 增补 `byte_at/char_at`；v4 回归 166 项。
- 2026-12-20 v4.25 回归确认：stage0 136 passed + 2 skipped；stage1b
  tests/run 140 passed、v4 165 passed；seed 自编译 SAME:0。
- 2026-12-20 v4.24 增量：type 增补 `is_num/is_handle`；v4 回归 165 项。
- 2026-12-20 v4.23 增量：type 增补标签谓词
  `is_int/is_float/is_str/is_arr/is_rec/is_null/is_function`；v4 回归 165 项。
- 2026-12-20 v4.22 增量：string 增补 `is_lower/is_upper`；v4 回归 164 项。
- 2026-12-20 v4.21 增量：string 增补 `is_ascii`；v4 回归 164 项。
- 2026-12-20 v4.20 增量：array 增补 `find_last_opt`；v4 回归 164 项。
- 2026-12-20 v4.19 增量：array 增补 `find_opt`；v4 回归 164 项。
- 2026-12-20 v4.18 增量：string 增补 `is_alnum`；v4 回归 164 项。
- 2026-12-20 v4.17 增量：string 增补 `is_digit/is_alpha/is_whitespace`；
  v4 回归 164 项。
- 2026-12-20 v4.16 回归补齐：fs 缺失文件路径覆盖；v4 回归 163 项。
- 2026-12-20 v4.15 回归补齐：新增 GC array/map 操作回归；v4 回归 163 项。
- 2026-12-20 v4.14 增量：array 增补 `sum`；边界 panic 回归补齐；v4 回归
  161 项。
- 2026-12-20 v4.13 增量：vec 增补 `sum`；v4 回归 157 项。
- 2026-12-20 v4.12 增量：array 增补 `min/max`，vec 增补 `slice`；v4 回归
  156 项。
- 2026-12-20 v4.11 增量：fs 增补 `remove_file/file_size`；v4 回归 155 项。
- 2026-12-20 v4.10 增量：fs 增补 `copy_file`；v4 回归 155 项。
- 2026-12-20 v4.9 增量：vec 增补 `first/last/min/max`；v4 回归 155 项。
- 2026-12-20 v4.8 增量：array 增补 `index_of/last_index_of/contains/count/
  copy/sort/first/last`，map 增补 `put_if_absent`；快照与 genesis seed
  同步；v4 回归 153 项。
- 2026-12-20 v4.7 增量：vec 增补 `resize/sorted`，string 增补 `reverse/
  split_at`；同步 IR 快照与 genesis seed；v4 回归 151 项。
- 2026-12-20 v4.6 增量：array 增补 `swap/fill`，string 增补 `trim_chars`
  系列并修正 `remove_prefix/suffix` 静态返回类型，map 增补 `extend`，fs 增补
  `append_file`；v4 回归 147 项。
- 2026-12-20 v4.5 容器 API 收尾：array 增补 `first_opt/last_opt/is_empty/
  reverse`，vec 增补 `fill` 等；同步 golden/IR 快照与 genesis seed；v4 144 项。
- 2026-12-20 v4.4 容器/字符串迭代：vec 增补 `insert_at/remove_at/sort/swap/
  index_of/last_index_of/count`，string 增补 `splitn/split_whitespace/
  replace_first/chars/bytes/is_empty` 等；新增大量 panic/边界回归（v4 142 项），
  bench 护栏约 19–20%。
- 2026-12-20 v4.3 Option 组合子补全（`unwrap_or_else/map_or/map_or_else/
  zip/xor`）与 GC 容器/扩容回归（v4 124 项）。
- 2026-12-19 v4.2 容器/字符串静态 API 扩充：`array.get_or`（runtime 原语）、
  `map.get_or/is_empty/clear`、`vec.get_or/first_opt/last_opt/is_empty/clear/
  extend`、`fs.read_file_opt`、`io.read_line_opt`、`string` 追加
  `trim_start/trim_end/remove_prefix/remove_suffix/split_once/lines/to_upper/
  to_lower/count/pad_left/pad_right/contains/rfind/rfind_opt` 及
  `parse_int_opt/parse_float_opt`；补齐 vec 的静态特判；新增大量 panic/GC/
  map.clear 复用回归（v4 110 项）。
- 2026-12-19 v4.1 Option/字符串静态 API 与编译器快路径：`Option<T>` 组合子
  全集（`map/filter/expect/and_then/or_else/or_with/flatten`）、
  `map.get_opt/remove_opt`、`vec.get_opt/pop_opt`、`array.at_opt`、
  `string.find_opt/rfind/rfind_opt/contains/starts_with/ends_with/trim/
  replace/repeat`；`c_bind_*` 角色与 runtime 原语静态签名（`__bind_func_type`）；
  `strict` 未解析类型归属模块与未绑定 var 统一修复；runtime 快路径：
  `nb_vec_push`、`format` 单扫描、批量数组/拷贝 memcpy、GC 对象表缓冲复用；
  `tests/run.py` 140 + v4 100，bench 护栏约 18–22%。
- 2026-12-19 v4.0 静态化/GC/静态库推进：`Option<T>` 值类型与
  `io.read_byte_opt`；`--strict` / `--strict-std` 全局严格检查（未解析类型、
  控制流/字段/下标/调用/比较/in/and-or 等）；`vec<T>`、`for let x<T>`；
  未标注标量函数调用点自动泛化；`std/core/{array,record,type,gc}` 通过
  `--strict-std`；静态库模块前缀符号、多库链接（`NBRT_H` 保护 + `NB_WEAK`
  文件表）、`str`/`handle` 裸 C ABI；GC 精确 kind 遍历、空闲块复用、基数排序、
  `NB_GC=stress` 回归与未初始化栈基址保护；`tools/bench.py --guardrail`。
  仍待：泛型类型参数/std 源码零 Any 迁移、逃逸回调单态化、精确栈根映射。
- 2026-12-16 v4.0 GC：`runtime/nbrt_gc.c` 保守标记-清除 GC，`std/core/gc`，
  全局根注册与栈上界。此前基础：类型后缀 `<T>` / 类型集合 / `expr<T>`
  转换 / `lmb` 三括号任意顺序；stage0/stage1a/stage1b 各自携带 `std/`；
  新增 stage1b C 种子与 `build_seed.py`；`stage1a` 冻结旧动态实现。
  v4 完整单态化/无 Any 迁移/GC 仍在推进。
- 2026-12-16 v3.64：T3 非逃逸 record 字面量栈分配（C 栈 `NbRec`+`NbVal[]`，
  `__name_escapes` 逃逸扫描）；`VERSION` → `0.3.64`。
- 2026-12-16 v3.63：`string.format` 快路径合并扫描、`type_of` 静态串缓存、
  map `nb_is_str` 私有原语、Record/Array 无预填构造；自编译 0.125 s；
  `VERSION` → `0.3.63`。
- 2026-12-16 v3.62：T3 静态字段写、Record/Array 字面量内联写入、
  `nb_len`/`nb_to_int` 裸 int 返回；自编译 0.125 s（-4.5%）；`VERSION` → `0.3.62`。
- 2026-12-16 v3.61：去装箱局部量扩到算术/比较/原语返回类型（裸 int 局部
  168→215）；`vec.to_array` C 原语；`string.format` 合法模板 C 快路径；
  自编译 0.142 s；`VERSION` → `0.3.61`。
- 2026-12-16 v3.60：T3 c_bind 原语直调（绕过 glue/argv 数组）与裸下标
  `nbx_at_i`/`nbx_set_at_i`；自编译 0.129 s（-3.5%）；`VERSION` → `0.3.60`。
- 2026-12-16 v3.59：T3 去装箱第一步——字面量初始化的局部 int/float 用裸 C
  `int64_t`/`double`，裸整数运算与比较、`if`/`while` 裸条件；纯整数循环
  探针 -8%；`VERSION` → `0.3.59`。
- 2026-12-16 v3.58：静态函数别名传播——`let g = f` / `let g = m.f` 指向模块
  顶层导出函数时调用点直调 `fn_N`；自编译 0.125 s；`VERSION` → `0.3.58`。
- 2026-12-16 v3.57：延迟字段定址 `pending_fields`（形参指向具体 rec shape
  时字段也可静态定址）+ 收窄冲突清理范围；C 1.35 MB、自编译 0.128 s、
  `nb_field_c` 调用点 1397→1102；`VERSION` → `0.3.57`。
- 2026-12-16 v3.56：T2a 约束冲突时清理相关变量类型（`__poison`），避免 T3
  字段静态定址在 `var` 换形状等类型错误程序上静默错编译；自编译 0.134–0.137 s，
  测试全过；`VERSION` → `0.3.56`。
- 2026-12-16 v3.55：T3 静态调用——模块顶层 `let f = lmb` 及 `mod.f` 导出函数
  直调 `fn_N(NULL, argv, argc)`，跳过 `nb_call`；自编译 0.131 s、CPython 28–29%，
  生成 C 1.56→1.39 MB；`VERSION` → `0.3.55`。
- 2026-12-16 v3.54：T3 首个消费方——类型推断默认接入，推断出具体 rec shape
  的字段访问降级为 `nbx_rec_at(常量下标)`；自编译 0.145 s、CPython 27–30%；
  RSS 130 MB；`VERSION` → `0.3.54`。
- 2026-12-16 v3.53：构建工具多线程拆分编译（`tools/split_c.py`，nblc 仍只产
  单 C 保持 fixpoint 不变）：generated C gcc 18 s→2 s；bootstrap ~10 s；
  split 后的 nblc 自编译 0.106 s、CPython 25%；`VERSION` → `0.3.53`。
- 2026-12-16 v3.52：模块顶层绑定改为 C 全局变量（消掉函数里 `depth>0` 槽位
  读）、顺序初始化后读免检；自编译 0.137→0.130 s、CPython 32–33%（护栏 35%）、
  RSS 104 MB、产物 1.22 MB；`VERSION` → `0.3.52`。
- 2026-12-16 v3.51：T3 起步——无嵌套 `lmb` 的函数把参数/顶层及块内绑定放 C
  局部变量（保留 uninit/immutable 语义与 depth 链），消掉约 2/3 槽位访问；
  自编译 0.164→0.133 s、CPython 34%（护栏 35%）；`VERSION` → `0.3.51`。
- 2026-12-16 v3.50：`string.format` 扫描减半 `__at` 调用、内部直调
  `array.slice`；新增内部原语 `nb_join_n`，format 末尾不再 `array.slice`
  （峰值 RSS 119→107 MB，自编译 ~34% CPython）；`VERSION` → `0.3.50`。
- 2026-12-15 v3.49：已知形状 record（`let r = record[...]` 及其别名）字段访问
  改编译期静态下标 `nbx_rec_at`；`record.keys` 按 shape 缓存字段名字符串；
  `VERSION` → `0.3.49`。
- 2026-12-15 v3.48：跨模块 `c_bind_func` 直调（`mod.at(...)`/`mod.type_of(...)`
  直接 `dcall` glue，产物 B0 1.62→1.52 MB）；模块记录改为不可变快照（写字段
  panic `immutable: module record`）；`VERSION` 起步进到 `0.3.48`。
- 2026-12-15 v3.47：编译器源码去反射（parser 越界检查改解析期登记、modules
  两遍在校验合并为单遍），自编译 0.176 → 0.160 s（CPython 42%）、峰值 RSS
  139 → 120 MB；生成代码与 runtime 不变（compare 0 差异）。
- 2026-12-15 v3.46：T2a 解耦——typecheck 移出默认编译路径（独立入口
  `stage1/tc.mud`），默认自编译回到 0.173 s（CPython 46%）/ RSS ~139 MB；
  T2a 本身无编译后优化，待 T3 消费类型后再并回。
- 2026-12-15 v3.45：T2a 整程序类型推断落地（`stage1/typecheck.mud`，推断 pass
  灰度开关 `NBLANG_TYPES=1`，默认不执行）；自编译 429 lambda 中 40% 函数类型
  完全具体；推断一次 +25 ms，默认自编译 0.217 s（CPython 49%）。详见
  `docs/types-plan.md` §3.0。
- 2026-12-15 v3.44：T1 record 静态形状落地——字段名进编译期 `NbShape` 描述符，
  对象 `{shape*, vals}`；旧 `nb_rec_new/rec_key` 保留兼容冻结 stage0。自编译
  0.183 → 0.176 s（CPython 的 39%），峰值 RSS 162 → 139 MB；140 + 136 passed，
  compare 0 差异，种子重封、anchor chain 通过。详见 `spec/changelog.md`。
- 2026-12-15 v3.43（规范先行）：新增 `11-types.md`——`var` 改为固定类型的
  可变绑定（不再允许换类型）、`lmb` 绑定得到推断出的箭头类型 `(T…) -> R`、
  record 是结构形状、动态键用 `map`；`00` §5–§7、`01` §2/§3.2/§3.3/§8、
  `guide` 同步；`tests/cases/scopes.mud` 去掉换类型演示。实现路线见
  `docs/types-plan.md`（T1 静态 shape record → T2 推断 pass → T3 去装箱）。
- 2026-12-14 v3.35：新增原语 `from_bytes`（`at(str, i)` 的逆运算），并把
  字符串构造的成本模型写进 `02` §3.3.1——分配次数 O(1)、与输出长度无关，
  `join` 必须 O(总字节)。实现：`to_string(int)` 改成"模块级 scratch 字节
  数组 + 一次 `from_bytes`"（1 次分配，10 万次实测 0.172 s → 0.064 s）；
  `format` 复用模块级片段数组、最后 `join` 一次（10 万次 0.322 s → 0.233 s；
  `format` *没有*照原文走目标数组，理由与实测见下面「实现取舍」）。
  由此 stage1 与 stage0 的产出仍逐字节相同，fixpoint / 自举全部重跑。
- 2026-12-13 按 v3.31 / `acc8fa7` 复核：删掉已吸收的条目（`unbound`、
  块值恢复顺序、路径原语、panic 文件名、`-ast` 浮点、`.libs` / `-deps`、
  `main` 元数、十六进制、入口名、`<mangled>`、模块名段首规则）。
- 2026-12-13 v3.32：A3 惰性绑定、A2 比较混搭、A4 角色列进规范后，
  “已知语义缺口”归零；实现侧补了浮点字面量越界、字符串判重键、
  `duplicate module name` 检查。
- 2026-12-14 v3.34：`std/core/map` 从线性查找改成**均摊 O(1)**（哈希桶 +
  插入序数组；小表仍走常数次线性比较）。原来"线性查找够用"那句与
  "编译器必须用 map 建符号表"合起来会把编译器逼成平方级，撤回。实测
  5000 次 put + 5000 次 get：线性 5.6 s → 哈希 1.0 s（同机同用例）。
- 2026-12-14 v3.33：S1 自举完成后放开四处性能相关的东西——
  `--release`（不生成 panic 位置插桩，`09` §6.1 / `04` §8）、runtime 物理
  组织自由（`02` §3 / `07` §1，实现拆成五个 `.c` + `libnbrt.a`）、热路径
  `static inline`（`09` §8）、`NbRec.hint` 字段缓存（`09` §1）。默认模式的
  **生成语句**不变，C 文本只因嵌入块多了内联定义而变化；stage0 与 stage1
  仍逐字节一致，fixpoint 不受影响。`--release` 链路单独验（stage0 没有这个
  开关）：见 `stage1/tests/release.py` 与 `fixpoint.py --release`。

### 实现取舍（规范没写清或只给了示例的）

- **搜索顺序**：`-I` 目录在前，然后入口目录、`<入口目录>/lib`、`NBLANG_PATH`
  （`04 §8`）。
- **判重键**：按 08 §1 的字面字符串——入口键 = 命令行参数原样，模块键 =
  搜索目录原样 + `/` + 模块名 + `.mud`；不 `abspath`、不 `normcase`。
  目录为空（入口在 cwd）时键里省略前导 `/`（否则会变成绝对根路径），这是
  唯一一处对公式的读法补充。`static/names` 锁了键的拼法，并用现场生成的
  fixture 验证同名不同文件会报 `duplicate module name`。
- **`open(2)` 的 flags 跨平台**：`std/core/fs` 写 POSIX flags（0 / 577 /
  438）。runtime 在 Windows 上把 POSIX flags 翻译成 CRT `_O_*` 并强制
  `_O_BINARY`，所以同一份 `.mud` 两边都能用；这是 runtime 的适配，不改语言。
- **文件表**：`nb_file_names` 的定义由生成的 C 提供，值是模块名；runtime
  只 `extern`，`nb_file_count` 同理。
- **`<mangled>` 的单射性**：`_U_` / `_S_` 都是三字符 token，`_` 只作为 token
  首字符出现，所以这套编码是**前缀码**（任意两个 token 互不为前缀），
  唯一可解码 ⇒ 单射。`static/names` 穷举长度 ≤ 4、字母表
  `a _ / U S 0` 的全部样本做交叉验证；若以后想换更直观的编码，
  `_`→`_5F`、`/`→`_2F` 是显然单射的替代方案。
- **C 顶层顺序**：glue 与 `fn_*` 前置声明插在 runtime 声明之后、模块全局之前
  （09 §8 没给 glue 的位置）。
- **标签清理**：未被 `goto` 引用的标签在降级收尾时删掉，保证 `-Wall` 不报
  `-Wunused-label`；`(void)cur;` / `(void)argv;` 用来消掉未用警告。
- **`for` 的推进**：`tidx = nb_add(tidx, nb_int(1))`；`continue` 跳到推进前
  的标签，`break` 跳到循环后。
- **`c_link` 的顺序**：`nbrt` 固定排第一（v3.17 起 `std/core` 不写
  `c_link "nbrt"`，编译器无条件链接），其余按模块初始化顺序/源码顺序取并集、
  去重保留首次（09 §8）。`#include` 同一条规则。
- **`<idx>` 的赋号**：lower 先按源码位置（行、列）给模块内全部六种 `c_bind_*`
  排序编号，再降级；写在 `lmb` 体里的绑定因此不随降级时机变化（07 §8）。
- **匿名 `c_bind_value` 的 getter 名**：规范只规定具名绑定的
  `nb_v_<mangled>_<binding>`；写在函数体里的匿名 getter 用 `_tmp<序号>`，
  同名不同符号再加确定性后缀。
- **Windows 的 `-lm`**：`std/c/math` 仍写 `c_link "m"`；构建脚本
  （`build.py` / `tests/run.py`）在 Windows 上丢弃 `-lm`，符号由 CRT 提供
  （10 §2）。
- **`format` 的构造路径**（v3.35，02 §3.3.1）：原文给的形状是"算总长 →
  写目标数组 → 一次 `from_bytes`"。但 nblang 里逐字节写是两个函数调用
  （`at` + `set_at`，含 record 字段查找与 arity 检查），实测约 170 ns/字节；
  编译器自举一次要调 18 万次 `format`，于是同一份 stage1 源码：目标数组版
  **2.59 s**、join 版 **1.53 s**——照原文写反而多花 1 秒。实现因此保留
  join 路径：字面段 `slice`（视图，不拷字节）+ 实参 `to_string` + 最后一次
  `join`（一次分配 + 逐段 memcpy，O(总字节)）。分配次数仍是 O(1)、与输出
  长度无关，但不是"每次 2 次"：典型 `format("{}: {}", [a, b])` 的 format
  本体是 3 次（片段数组切片 + `join` + 1 条字面段），再加每个非 str 实参的
  `to_string` 1 次；纯 `"{}"` 模板 + str 实参才是 2 次。要严格 2 次得给
  runtime 加批量拷贝原语（如 `nb_write_bytes(dst_off, src_str, from, to)`），
  那属于 02 的契约变更，本轮没做。
- **测试专用绑定**：`zstatus.mud` 等测试模块直接 `c_bind_func` 绑 libc
  来覆盖角色分支，它们不是 `std/c` 的一部分。

---

## 路线图

| 阶段 | 目标 | 状态 |
|---|---|---|
| **S0** | Python 写的编译器 + C 运行时 + std + 测试 | ✅ 本文档描述的版本 |
| **S1** | 用 nblang 重写编译器（stage1），与 stage0 做 fixpoint：同一份源码产出逐字节相同的 C | ✅ 完成：c0 = c1 = c2（1,354,269 字节），三方差分一致（[`stage1/`](stage1/)） |
| **S5** | `nblc -S`：直接产汇编 | 未实现（`-S` 报用法错误） |
| **S7** | 自写运行时：最小 libc 子集 + `_start`，全链脱离 gcc/binutils/libc | 未开始 |

S1 与 stage0 共用 v3.33 的降级形状（`nb_set_here`、
带 depth 的槽位读写、块入口一次性建槽、后序临时变量编号）和 07 §8
的 glue 形状（`nb_c_<mangled>_g<idx>` + `nb_wrap_…`，`int` 用 `int64_t`，
`<idx>` 按源码位置），否则 fixpoint 会以很难定位的方式失败。

## 开发约定

- 代码注释用中文；C 产物里**没有**注释（09 §8），注释只存在于源码与被内嵌的
  `nbrt.h` 之外的头文件里。
- 改动 runtime 的 `nb_*` 签名 = 改编译器与 runtime 的私有契约：要同时改
  `runtime/nbrt.h`、`runtime/nbrt_*.c`、`stage0/lower.py` 的 glue 与生成的 C，
  然后重跑全量用例。
- 改 `lower.py` / `emit_c.py` 后先跑 `python tests/run.py`；`--update` 只在
  **确认新输出正确**时用来重写快照。
- 新增 std 模块：放在 `std/core/` 或 `std/c/`，模块名即 `import` 字符串；在
  `02 §3` 的分组表里找到对应原语，缺表就先补规范。
- 生成 C 的格式改动（缩进、空行、声明顺序）属于“契约改动”，必须同步
  `09-lowering.md` 并重跑 `static/deterministic`。

## 许可

GPL-3.0（见 [LICENSE](LICENSE)）。
