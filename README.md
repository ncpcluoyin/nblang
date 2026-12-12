# nblang — stage0 编译器

nblang 是一门 **Lisp 骨架、C 命名、Rust 块语义**的小语言：`let/var/lmb` 三个
绑定形式、一切皆表达式、块的值是最后一条不带分号的语句。

本仓库是它的 **stage0 实现**——也就是自举链的第一级：

```
.mud 源码  --nblc(stage0, Python)-->  固定格式的 C  --cc-->  可执行文件
                                      + nbrt（C 运行时，单独编译）
```

`nblc` **只产 C 文本，从不调用外部程序**；`cc` 由外层的 `build.py` 或
`tests/run.py` 调用。仓库里还有：

- 冻结规范 [`spec/`](spec/)（`00`–`09`，S0 冻结在 **v3.13**）；
- 标准库 `std/core/*`（薄绑定 + 纯 nblang 组合层）与 `std/c/*`（外部 C 库绑定）；
- C 运行时 `runtime/nbrt.{h,c}`；
- 91 项回归测试、VS Code 语法高亮扩展、若干示例程序。

当前状态：**S0 完成，S1（用 nblang 重写编译器并做 fixpoint）尚未开始**。
下文如实记录实现与规范之间的全部偏差，见[已知偏差与规范缺口](#已知偏差与规范缺口)。

---

## 现在能做什么

- 多模块程序：`import("std/core/io")` 从搜索路径解析，`main` 是唯一入口；
- 值：int（64 位有符号）、float（fp64）、str（UTF-8/字节）、arr、record、
  function、null、handle（FFI）；
- 编译期名字解析：找不到名字是**编译错误**，不是运行期 panic；
- 闭包与递归（含相互递归）、`if/else`、`while`、`for`、`match`、`break/continue/return`；
- FFI：`c_header` / `c_link` / `c_bind_func` / `c_bind_value`，覆盖 `math`、
  `ctype`、`stdio`、`stdlib`、`zlib` 等；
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
gcc -std=c11 -O2 build/hello.c build/nbrt.o -o build/hello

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
           cc -c runtime/nbrt.c -o build/nbrt.o # 运行时库（每次重编）
           cc x.c nbrt.o -o x                   # 链接
```

- **两个编译单元**：生成的 C 只负责用户代码；运行时是仓库里的真 C 源码
  `runtime/nbrt.c`，由 `build.py` 单独编成 `build/nbrt.o` 后链接。
- `runtime/nbrt.h` 是公共声明，`nblc` 在编译期读它并**原样嵌进生成的 C**
  （09 §8：先 `#include`，再 runtime 原型）。所以 `nbrt.h` 里不允许有注释、
  版本号、include guard——这些会跟着进产物；这条有静态检查兜底。
- **目录约定**：`stage0/`、`runtime/`、`std/` 是源码；`build/` 只放产物
  （`.o`、可执行文件、测试中间物），两者不混。
- `-I .` 让模块名 `std/core/io` 解析到仓库根下的 `std/core/io.mud`；
  `build.py` 总是把仓库根加进搜索路径。

### 一次链接的产物

除了可执行文件，`nblc` 还会在 C 输出旁边写一个 `<输出>.libs`，内容是
`c_link` 收集到的外部库（如 `-lz`、`-lm`），首行是 `-lnbrt`。`build.py` 读到
这些 flag 后把 `-lnbrt` 换成 `build/nbrt.o`，其余原样交给 `cc`。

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
| `-tokens` | 打印 token 流，每行 `<kind> <text> @<line>:<col>`（快照测试用） |
| `-ast` | 打印与源码同形的紧凑 AST（快照测试用） |
| `-ir` | 打印 09 §9 的降级文本（每行一条 IR 指令，快照测试用） |
| `-S` | S5 才定义；现在报用法错误并退 2 |
| `-I DIR` | 追加模块搜索目录，可重复；**排在默认搜索路径最前** |
| `-deps` | 打印 `<模块>: <依赖>...`，依赖在前 |
| `-o PATH` | 输出路径。不产可执行文件；非 `.c` 后缀会 warning |
| `-v` / `--version` | 打印 `nblc 0.3.0` |
| `-V` / `--verbose` | 打开 debug 消息（stderr），不影响 C 产物 |

退出码（01 §12）：**0** 成功；**1** 编译错误；**2** 用法错误或编译器内部
不变量被打破。`-tokens/-ast` 等模式的产物写 stdout，消息一律写 stderr，
错误/警告带源位置。

### `build.py`（一站构建脚本）

```
build.py file.mud [-o PATH] [--cc CC] [--cflags FLAGS]
                  [--keep-c] [--emit-only] [-V] [--run [-- ARG...]]
```

| 选项 | 行为 |
|---|---|
| `-o PATH` | 可执行文件路径（默认 `build/<源文件 stem>`） |
| `--cc` | C 编译器（默认 `$CC` 或 `gcc`） |
| `--cflags` | 编译/链接 flag（默认 `-std=c11 -O2`） |
| `--keep-c` | 保留生成的 C 与 `.libs` |
| `--emit-only` | 只生成 C，不编译不链接 |
| `-V` | 把 `-V` 转给 `nblc`，打印各阶段摘要 |
| `--run` | 构建成功后运行；`--` 之后的参数原样传给程序 |

`build.py` 的退出码：0 成功；1 `nblc`/`cc` 失败；`--run` 时返回被运行程序的
退出码。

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

数组是定长原语（`filled/len/at/set_at/slice`），“可增长”是 `std/core/vec`
用 nblang 写的库。`[x: 1]` 不是记录，记录必须带 `record` 前缀。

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

四个关键字（`spec/07-ffi.md`）：

```nblang
c_header "zlib.h";                                     ;; 往生成的 C 里加 #include
c_link "z";                                            ;; 往 <输出>.libs 里加 -lz

let compress2 = c_bind_func("compress2",
                            [out_bytes, str, int], bytes);  ;; 参数角色顺序 = C 形参顺序
let seek_set  = c_bind_value("SEEK_SET", int);              ;; 每次读取都重新求值

export compress2, seek_set;
```

参数角色：`int`（C `long`）、`float`（C `double`）、`str`（`const char*, size_t`
展开成一个语言实参）、`value`（`NbVal`，不检查）、`handle`（`void*`）、
`out_bytes`（`char*, size_t*`，语言侧一个容量实参）。返回角色：`value`、`int`、
`float`、`str`、`handle`、`handle!`、`status`、`bytes`、`none`。

`c_bind_*` 必须直接作顶层 `let`/`var` 的初始化式（放进函数里是编译错误）。
绑定层没有逻辑：转换、断言、panic 全在 runtime 的 glue 辅助里完成。

### 错误与 panic

| 类别 | 时机 | 表现 |
|---|---|---|
| 编译错误 | scan/parse/validate/lower | `file:line:col: error: <msg>`，退 1 |
| 参数个数 | 调用时 | `panic: <file>:<line>:<col>: <fn>: want N args, got M`，退 2 |
| 语义错误 | 运行期 | `panic: …`（类型、越界、除零、不可变、未初始化等），退 2 |

panic 的 `file` 是**合成的模块名**（`<模块名>.mud`），产物里不出现物理路径。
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
  nbrt.c             实现；编成 build/nbrt.o，与生成的 C 链接
std/                 标准库（.mud）
  core/              薄绑定 + 纯 nblang：array record string io fs type vec map
  c/                 外部 C 库绑定：math ctype stdio stdlib zlib
examples/            示例：hello / fib / wc / math_demo / guess
editors/vscode/      VS Code 语法高亮扩展（无 LSP）
tests/               回归测试：运行 / 编译错误 / CLI 快照 / IR 快照
spec/                冻结规范 00–09 + changelog + guide
build.py             nblc + runtime + cc 的一站式脚本
guess.mud            仓库根目录的猜数字程序
toy.mud              仓库根目录的玩具程序
```

`build/` 是产物目录（已 gitignore）：`nbrt.o`、可执行文件、测试中间物。

---

## 实现架构

### 流水线

```
scan(入口)                          modules.py
  ├─ 读文件、tokenize
  ├─ 只看顶层形状：export / c_header / c_link / let x = import("m")
  ├─ 模块名 → 路径（-I 在前，然后入口目录、<入口目录>/lib、NBLANG_PATH）
  ├─ 判重（模块名不含 . / ..，直接比路径字符串）、环检测、file_id 分配
  └─ 入口 = 可达模块中唯一导出 main 的那个
逐模块 parse（各出独立 AST）         parser.py
validate（main 形态、import 位置、跨模块字段、c_bind_* 位置）
lower（编译期名字解析 + 09 的降级模板）  lower.py
emit_c（按 09 §8 拼 C 文本；-ir 输出 §9 的文本形式）  emit_c.py
```

每个阶段失败都带位置消息并退 1；只有内部不变量被打破才退 2。

### 编译期名字解析

`Sym` 在 lower 阶段解析成 `(depth, idx)`：

- 每个块一个 `NScope`；`let`/`var` 按块内出现顺序编号，函数参数是函数体块的
  0..k-1，`for` 变量是循环体块的 0 号槽；
- 找不到名字是**编译错误** `unbound: x`（退 1），不是运行期 panic；
- 一个块的绑定在块入口一次性 `nb_slot_def`，所以同块前向引用是运行期
  `uninitialized: x`，跨块不会出现这个名字；
- 闭包捕获的是 `cur` 指针；调用时 `NScope *cur = nb_scope_new(env, n)`。

### 运行期表示

- `NbVal` 固定 16 字节：`int64_t tag` + `union { int64_t i; double f; void *p; }`；
  tag 见 `spec/01-semantics.md §2`，未初始化槽是 `-1`；
- 堆对象：str / arr / rec / function（闭包）/ handle；`NScope` 是
  `{ parent, n, slots, frozen }`，只读位在槽位上，因此闭包捕获后依然生效；
- arena 按 1MB 块分配、16 字节对齐、只增不减；耗尽直接写
  `panic: out of memory\n` 后 `_Exit(2)`，不做 malloc；
- panic 输出 `panic: <file>:<line>:<col>: <msg>`，直接写 fd 2 后 `_Exit(2)`；
- Windows 用 CRT 的 `_read/_write/_open/...`，POSIX 用 `<unistd.h>`；平台差异
  只在 runtime 里，语言与生成的 C 不分平台。

### 生成的 C

- 每个 nblang 函数 → 一个 C 函数
  `static NbVal fn_<k>(NScope *env, NbVal *argv, int64_t argc)`；
- 每个模块的顶层语句 → `static NbVal init_<模块>(void)`，模块记录存在
  `NbVal nb_mod_<mangled>`（`/` 换 `__`）；
- 函数体是**平坦的 goto 风格**：开口处一次性声明 `t*` / `a*`，之后是直线语句，
  作用域用 `cur = save*` 显式进出，没有嵌套花括号；
- 顶层声明顺序：`#include` → runtime 原型 → 文件表 → `nb_mod_*` 全局 →
  FFI glue → `fn_*` 前置声明 → `fn_*`/`init_*` → `main`；
- 文件表 `nb_file_names` / `nb_file_count` 由生成的 C 定义，runtime 只
  `extern`，panic 时用它把 `file_id` 换回模块名。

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

每个 `c_bind_func` 在生成的 C 里展开成一族 glue：

- `nb_wrap_<mod>_<name>` / `nb_c_<mod>_<name>`：真正的 C 调用点，按角色展开
  实参（`str` 拆成指针+长度、`out_bytes` 拆成缓冲区+长度指针）；
- `nb_v_<mod>_<name>`：`c_bind_value` 的零参 getter；
- 参数角色校验、返回角色转换、`status`/`handle!` 的 panic 由 runtime 的
  `nb_arg_*` / `nb_scalar_*` / `nb_str_take` 等辅助完成。

这些符号不出现在任何 `.mud` 里，是编译器与 runtime 的私有契约。

### `std` 分层

| 模块 | 内容 |
|---|---|
| `std/core/io` | `read_fd write_fd open close isatty environment arguments exit panic` + `read_byte read_line read_all write say print` + `stdin/stdout/stderr` |
| `std/core/fs` | `file_exists read_file write_file` |
| `std/core/array` | `filled len at set_at slice` |
| `std/core/string` | `format join find split character_code character parse_int parse_float to_string` |
| `std/core/type` | `type_of to_float to_int` |
| `std/core/record` | `field set_field has_field keys`（02 分组表漏了这一组，见偏差） |
| `std/core/vec` | `new push pop get set len to_array` |
| `std/core/map` | `new put get has remove keys len` |
| `std/c/*` | `math` `ctype` `stdio` `stdlib` `zlib` |

分层的目标（`spec/02-builtins.md §3`、`08-modules.md`）：runtime 只留
“语言写不出来的部分”（syscall、类型分派、边界检查），能写的组合逻辑一律用
nblang 写在 `std/core` 里。`format` 的实参是**数组**：`format("{} {}", [a, b])`，
语言没有变参声明（00 §3），详见偏差表。

---

## 测试

```sh
python tests/run.py              # 全部回归（当前 91 项）
python tests/run.py -k panic     # 只跑名字含 panic 的
python tests/run.py --update     # 用当前输出重写期望文件
```

| 目录 | 内容 |
|---|---|
| `tests/cases/*.mud` | 能编译运行的程序：`.in`（stdin）/ `.out`（stdout）/ `.err`（stderr）/ `.status`（退出码）/ `.args`（argv） |
| `tests/compile_errors/*.mud` | 必须编译失败：比对 `nblc` stderr 原文，期望退 1 |
| `tests/cli/*.mud` | `-tokens` / `-ast` 快照 |
| `tests/ir/*.mud` | `-ir` 快照 |

`tests/cases/lib/` 与 `tests/compile_errors/lib/` 下是测试专用的小模块：
`prelude.mud` 把常用的 `io/string/array/type` 聚合成一个别名模块，
`pair.mud`、`mem_null.mud`、`zstatus.mud` 是 FFI/边界用例的辅助模块。

另有三个静态检查：

1. `static/runtime_contract`：`runtime/nbrt.h` 里每个 `nb_*` 声明在
   `runtime/nbrt.c` 里有实现；`std/**` 里每个 `c_bind_func("nb_…")` 都在
   声明表里；`nbrt.h` 不许有注释（它会被原样嵌进生成的 C，09 §8）。
2. `static/deterministic`：同一份源码两次 `nblc -o` 的 C 逐字节相同；产物不含
   仓库绝对路径、版本号、`nblc`、注释、CRLF；并加 `-Wall -Wextra -Werror`
   编译一次，保证 09 §10 第 8 条。
3. 每个运行用例的 C 都用 `-Wall -Wextra` 编译。

覆盖范围：整数/浮点语义、字符串/数组/记录、闭包与递归、控制流与 match、
`vec`/`map`、模块、FFI（math/ctype/zlib/malloc/rand）、stdin 的
`read_line/read_byte/read_all/EOF`、文件读写、各类 panic、编译期错误、CLI/IR
快照。zlib 是可选依赖，缺的时候相关用例自动 SKIP。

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
扩展：`.mud` 自动识别为 nblang，覆盖关键字、运算符、字符串、数字、记录字段、
函数调用、FFI 角色与注释。不含 LSP。

```sh
python editors/vscode/tests/check.py     # 静态自检（JSON、include、正则、示例）
```

装法见扩展目录的 README（`code --install-extension` / F5 调试）。

---

## 与规范的对应关系

| 规范 | 实现位置 |
|---|---|
| `00` 词法/文法/优先级 | `stage0/lexer.py`、`stage0/parser.py` |
| `01` 值/作用域/闭包/控制流/panic | `stage0/lower.py`、`runtime/nbrt.c` |
| `02` runtime 契约与 std 分层 | `std/**`、`runtime/nbrt.h`、`runtime/nbrt.c` |
| `03` 项目组织 | 本 README 的目录结构、`tests/` |
| `04` token/AST/流水线/命令行 | 各模块 docstring、`stage0/nblc.py` |
| `05` 自举 | 本文「路线图」 |
| `06` 路线图 | 本文「路线图」 |
| `07` FFI 角色与 glue | `stage0/parser.py`（校验）、`stage0/lower.py`（glue） |
| `08` 模块系统/扫描期 | `stage0/modules.py` |
| `09` 降级形状/确定性 | `stage0/lower.py`、`stage0/emit_c.py`、`tests/run.py` 的静态检查 |

---

## 已知偏差与规范缺口

规范冻结在 v3.13，但文档之间仍有打架/未写清的地方。实现取舍如下；改规范时
应逐条处理。**任何一条都可能在 S1 fixpoint 上暴露**，所以这里写得比较细。

### 必须记录的语义缺口

- **`format` 的变参形态写不出来**。`02 §3.3` 与 `guide §7` 写
  `format(tpl, …rest)`，`02 §1` 说 `rest` 是变参通道，但 `00 §3` 的 `lmb`
  形参只有 `(let|var) SYMBOL`，语言没有任何“变参形参/展开数组做实参”的语法。
  因此 stage0 把 `format` 定义为 `format(tpl, args 数组)`，`args` 必须是
  str 才可以 join；所有示例/测试/guide 风格的调用都改成了
  `format("{} {}", [a, b])`。要修就得给语言加 `rest` 形参（语法级改动），
  不是实现能单方面解决的。
- **`unbound` 是编译错误**（v3.13 改语义）。旧的运行期 `unbound` panic 用例
  已改成 `tests/compile_errors/err_unbound.mud`。
- **实现私有的 `nb_slot_set` 多一个 depth 参数**：09 §5.3 的模板写
  `nb_slot_set(cur, idx, v)`，但闭包要能写外层槽位，3 个参数不够。这里实现为
  `nb_slot_set(NScope *cur, int64_t depth, int64_t idx, NbVal v)`；depth=0 就是
  模板里的当前块。S1 必须采用同一扩展，否则 fixpoint 对不上。
- **`nb_slot_def` 在块入口一次性发出**（而不是等 `let` 语句），否则同块前向
  引用拿不到槽位名字、只能报错或输出错误的 name。`let` 语句本身只做
  “求值 + `nb_slot_set`”。
- **临时变量编号按 09 §4 的后序规则**：子节点先编号、父节点后编号。09 §5 的
  模板把结果临时变量写在子节点之前（例如 `t2 = <a>; t3 = <b>;`），两者矛盾；
  这里以后序规则为准，模板编号只当示意。
- **`while` / `for` 的结果临时变量在循环前先置 `nb_null()`**：09 §5.8 把
  `break` 标签放在 `t0 = nb_null()` 之后，导致 break 路径上结果临时变量
  未初始化。这里先置 null，再让正常出口与 break 都得到 null。
- **块值在恢复 `cur` 之前写出**：块尾可能是 `nb_slot_get(cur, …)`，先
  `cur = save` 再赋值会读错作用域；实现里先写块结果，再恢复 cur。
- **`c_bind_value` 不占槽位**：01 说“名字就是槽位”，但 07 §4 要求每次读取都
  重新读 C 符号，槽位模型表达不了“动态读取”。lower 把这种绑定解析成对
  `nb_v_<mod>_<name>()` 的调用，不分配槽；导出时也调一次 getter。
- **runtime 是独立编译单元**，不是嵌在生成的 C 里。09 §8 写“先 #include，再
  runtime 原型”，09 §6 又写 `static NbHere nb_here`（暗示单 TU）。这里取
  前者：`runtime/nbrt.h` 的声明原样进生成的 C，`runtime/nbrt.c` 编成
  `build/nbrt.o` 由 build.py 链接；`nb_here`/`nb_file_names` 由生成的 C 与
  runtime 通过 `extern` 对接。`<输出>.libs` 里含 `-lnbrt`，build.py 会把它
  换成 nbrt.o。
- **panic 的文件名用合成模块名**：`file_id → <模块名>.mud`（入口文件用
  文件名 stem 并做 C 标识符消毒）。这样产物不含物理路径、跨目录编译也稳定；
  代价是 panic 消息里没有完整相对路径。
- **FFI 返回角色**：07 §3 说 `int/float/str/handle` 是“返回 NbVal 并断言”，
  但 §7 的 `sqrt → float` 例子与 02 的 runtime 契约要求 C 返回标量。实现取
  可实现语义：`value` = C 返回 `NbVal`（runtime 原语用），`int`/`float`/`str`
  = C 返回标量并转换，`handle`/`handle!` = C 返回 `void*`。
- **`==` 与比较的类型混合**：01 §6 允许数值提升，02 §3 比较表写“混合即错”。
  实现按 01（数值提升；`==` 对引用类型 panic `use is`）。
- **`std/core/record` 是补出来的**：02 §3 数据表列了 `field/set_field/
  has_field/keys`，但分组表没有对应的 std/core 模块；按 §3.0“每个原语由且仅
  由一个模块导出”补了 `std/core/record`。
- **`panic` 的私有重复绑定**：`std/core/string`、`vec`、`map` 需要 panic，
  但不能 import `std/core/io`（io 反过来 import string/vec），否则循环依赖。
  这三个模块各自**不导出**地绑了一个 `nb_panic`。更好的修法是把 panic 下沉到
  一个更底层模块，或在 02 §3.0 明文豁免。
- **路径原语已删除**（02 §3 路径一节）：模块名字符集受限后不需要 normalize；
  仓库里也没有 path 模块。
- **`open(2)` 的 flags 跨平台**：`std/core/fs` 写 POSIX flags（0 / 577 /
  438）。runtime 在 Windows 上把 POSIX flags 翻译成 CRT `_O_*` 并强制
  `_O_BINARY`，所以同一份 `.mud` 两边都能用；这是 runtime 的适配，不改语言。
- **`str` 参数角色展开成两个 C 形参** `(const char*, size_t)`。只收单个
  `const char*` 的 C 函数（puts/strlen/fopen）不能直接绑定，按 07 §9 写 shim
  或在语言侧用原语。
- **`int` 角色是 C `long`**：Windows LLP64 下 `long` 是 32 位，而语言 int 是
  64 位；FFI int 通道超过 2^31 会截断。这是 02 §1 的既定形状，glue 里保持。

### 实现取舍（规范没写清的）

- **搜索顺序**：`-I` 目录在前，然后入口目录、`<入口目录>/lib`、`NBLANG_PATH`
  （`04 §8`）。
- **文件表**：`nb_file_names` 的定义由生成的 C 提供，runtime 只 `extern`；
  `nb_file_count` 同理。
- **C 顶层顺序**：glue 与 `fn_*` 前置声明插在 runtime 声明之后、模块全局之前
  （09 §8 没给 glue 的位置）。
- **标签清理**：未被 `goto` 引用的标签在降级收尾时删掉，保证 `-Wall` 不报
  `-Wunused-label`；`(void)cur;` / `(void)argv;` 用来消掉未用警告。
- **`for` 的推进**：`tidx = nb_add(tidx, nb_int(1))`；`continue` 跳到推进前
  的标签，`break` 跳到循环后。
- **`c_link` 的顺序**：`nbrt` 固定排第一，其余按模块扫描顺序去重追加。

---

## 路线图

| 阶段 | 目标 | 状态 |
|---|---|---|
| **S0** | Python 写的编译器 + C 运行时 + std + 测试 | ✅ 本文档描述的版本 |
| **S1** | 用 nblang 重写编译器（stage1），与 stage0 做 fixpoint：同一份源码产出逐字节相同的 C | 未开始 |
| **S5** | `nblc -S`：直接产汇编 | 未实现（`-S` 报用法错误） |
| **S7** | 自写运行时：最小 libc 子集 + `_start`，全链脱离 gcc/binutils/libc | 未开始 |

S1 的启动条件是 09 §10 的确定性检查单全部通过——目前 S0 自己满足（测试
`static/deterministic`），但上面「已知偏差」里与 09 模板不一致的几处
（`nb_slot_set` 的 depth、临时变量编号、块值写出的时机）必须由 stage1 采用
同一套约定，否则 fixpoint 会以很难定位的方式失败。

## 开发约定

- 代码注释用中文；C 产物里**没有**注释（09 §8），注释只存在于源码与被内嵌的
  `nbrt.h` 之外的头文件里。
- 改动 runtime 的 `nb_*` 签名 = 改编译器与 runtime 的私有契约：要同时改
  `runtime/nbrt.h`、`runtime/nbrt.c`、`stage0/lower.py` 的 glue 与生成的 C，
  然后重跑全量用例。
- 改 `lower.py` / `emit_c.py` 后先跑 `python tests/run.py`；`--update` 只在
  **确认新输出正确**时用来重写快照。
- 新增 std 模块：放在 `std/core/` 或 `std/c/`，模块名即 `import` 字符串；在
  `02 §3` 的分组表里找到对应原语，缺表就先补规范。
- 生成 C 的格式改动（缩进、空行、声明顺序）属于“契约改动”，必须同步
  `09-lowering.md` 并重跑 `static/deterministic`。

## 许可

仓库暂未声明许可证；在明确之前，请勿默认可以再分发。