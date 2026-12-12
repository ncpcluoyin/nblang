# std 与 runtime 契约（冻结 v3.17）

## 0. 原则：编译器里没有"名字 → 语义"的表

v1.0 之前，编译器持有一张内建动词表。那是最割裂的地方：关键字在语法里，内建在表里，用户函数在源码里，三者互不相干。

现在编译器只知道三件事：

| 类别 | 例子 |
|---|---|
| **语法关键字** | `let` `var` `if` `while` `for` `match` `lmb` `import` `export` `c_header` `c_link` `c_bind_func` `c_bind_value` |
| **运算符与优先级** | `+ < == and or not in is` …，纯语法，见 `00-syntax.md` §2 |
| **名字是绑定** | 其余一切，绑的值可能是 `function`、常量、任何东西 |

名字一律是普通绑定，与用户变量同类。实现来源有三种，**声明形式只有一种**（`c_bind_func` 或 `lmb`）：

```nblang
let len    = c_bind_func("nb_len",  [value], int);          ;; runtime 原语
let crc32  = c_bind_func("crc32",  [int, str], int);        ;; 外部 C 库
let say    = lmb (let x) { write(1, string.format("{}\n", [x])) };  ;; 纯 nblang 实现
```

（上面 `say` 里的 `write` 和 `string` 来自同一模块的其它绑定与 import；`std/core/io` 的完整形态见 `08-modules.md` §8。）

编译器只需要认识 `c_bind_func` 这一种外部声明，并把它翻译成对符号的调用。它不知道 `len` 做什么，也不需要知道。

**运算符不在此列。** `+` 是语法：解析器按优先级构造树，代码生成期调用 runtime 的辅助符号（`nb_add` 等）。这些辅助符号的签名是**编译器与 runtime 之间的私有契约**，不通过 `c_bind_func` 声明，也不出现在任何 `.mud` 里。为什么必须这样：没有语法层面的运算符就没有优先级，而优先级是这套文法能读的前提。

**代价与自由**：`+` 可以内联成一条指令，也可以调 `nb_add`。规范只要求语义一致，不承诺性能。

## 1. 参数角色与返回角色

参数角色（封闭集合）：

| 角色 | C 侧 | 语言侧 |
|---|---|---|
| `int` | `long` | int，1 个实参 |
| `float` | `double` | float，1 个实参 |
| `str` | `const char*, size_t` | str，1 个实参 |
| `value` | `NbVal` | 任意值，不做检查 |
| `handle` | `void*` | handle |
| `out_bytes` | `char*, size_t*` | 1 个 int 作容量；生成两块 C 实参，见 `07-ffi.md` §2 |
| `rest` | `NbVal*, long n` | 从该位置起的全部实参，装成 arr；必须最后 |

`value` 是让 runtime 自己分派的通道：`len` 要同时接受 str、arr 与 rec，靠它。`rest` 是变长通道：`format`、`split`、`record` 靠它。

返回角色：

| 角色 | 含义 |
|---|---|
| `(value)` | 返回 `NbVal`，不检查 |
| `(int)` `(float)` `(str)` `(handle)` | 返回 `NbVal` 并**断言**类型，不符即 panic |
| `(status)` | 返回 `long`，0 成功给 `null`，非 0 panic `c function 名字 failed: 码` |
| `(bytes)` | 必须有 `buf` 组，返回缓冲区里 `out_len` 长度的字节 |
| `(none)` | 丢弃返回值 |

## 2. 三层，不是一层

| 层 | 模块 | 实现 | 依赖 |
|---|---|---|---|
| runtime | `nbrt`（C） | 算术、内存、字节、syscall | 无 |
| `std/core` | `.mud` | runtime 原语的声明 + nblang 写的组合层 | 只依赖 `nbrt` |
| `std/c` | `.mud` | 外部 C 库绑定 | libc / 第三方 |

`06-roadmap.md` 的 S7 要求全链脱离 libc，只有前两层能在那里活下来。

## 3. runtime 契约

`nbrt` 导出的符号。**这里是语义的定义处**，编译器不参与。

原语按主题分组进 `std/core` 的小模块，模块内用短名导出：

| 模块 | 导出 | 实现 |
|---|---|---|
| `std/core/array` | `filled` `len` `at` `set_at` `slice`（**定长**，没有任何增长操作）；`len` 同时接受 str 与 rec | 薄绑定 |
| `std/core/string` | `format` `join` `find` `split` `character_code` `character` `parse_int` `parse_float` `to_string` | 混合，见 §3.3 |
| `std/core/io` | `read_fd` `write_fd` `open` `close` `isatty` `environment` `arguments` `exit` `panic`，加上 §3.1 规定的便利层 | 薄绑定 + nblang |
| `std/core/fs` | `file_exists`（再导出原语），加上 §3.1 规定的便利层 | 薄绑定 + nblang |
| `std/core/type` | `type_of` `to_float` `to_int` | 薄绑定 |
| `std/core/record` | `field` `set_field` `has_field` `keys` | 薄绑定 |

"薄绑定" = 一层 `c_bind_func`，没有逻辑；"nblang" = 用语言自己写。后者的多少决定了 runtime 多大，**能写的一律写成 nblang**。

### 3.0 原语不是全局名字

下表每个原语都由**且仅由**一个 `std/core/*` 模块导出：

```nblang
let io = import("std/core/io");
io.read_fd(io.stdin, 4096)          ;; ✓
read_fd(0, 4096)                    ;; ✗ 语言没有全局函数名
```

语言里没有内置函数，也没有全局绑定的运行时符号——只有关键字和字面量是"自带"的。分组表（§3 顶部那张）就是"谁导出谁"的唯一答案，所以同一个功能不会有两种调用方式。

**"唯一"约束的是导出。** 运行时原语可以被多个 `std` 模块在内部**私有**再绑一次，只要只有一处 `export` 它。这不是例外而是必需：`std/core/string` 要用 `panic`，`std/core/io` 要 import `string` 来 `format`，只允许一处导出的绑定就会成环。

### 3.1 `std/core` 必须提供的接口

**这一节是规范，不是建议。** 原语精简是为了让 runtime 小，但用户不该为此写样板代码——所以便利层同样要有名字，缺了就是实现不合规。

读的粒度，四种都要有：

| 名字 | 输入 | 输出 | 语义 |
|---|---|---|---|
| `read_fd` | `fd, max` | str | **原语**。一次 `read(2)`，可能比 `max` 短，`""` 是 EOF |
| `read_byte` | `fd` | int 或 `null` | 一个字节；EOF 给 `null` |
| `read_line` | `fd` | str 或 `null` | 一行，**不含行尾换行**；EOF 且无残留给 `null`；最后一行没有换行也算一行，下次 null |
| `read_all` | `fd` | str | 读到 EOF 的全部字节 |

文件层：

| 名字 | 所在模块 | 语义 |
|---|---|---|
| `read_file` | `std/core/fs` | 整个文件，等价于 `open` + `read_all` + `close` |
| `write_file` | `std/core/fs` | 覆盖写整个文件 |
| `file_exists` | `std/core/fs` | 0/1，可读且存在 |

输出便利层（`std/core/io`）：

| 名字 | 语义 |
|---|---|
| `write(fd, s)` | 写字符串，不追加换行 |
| `say(x)` | `write(stdout, to_string(x))` 再补 `"\n"` |
| `print(x)` | 同上，不补换行 |

### 3.2 容器库必须提供的名字

`vec` 与 `map` 是库不是原语（C 没有），但**接口同样归规范管**：

| 模块 | 必须导出 |
|---|---|
| `std/core/vec` | `new` `push` `pop` `get` `set` `len` `to_array` |
| `std/core/map` | `new` `put` `get` `has` `remove` `keys` `len` |

`vec.to_array` 返回一个截到当前长度的数组，这样 `string.join(vec.to_array(v), "")` 就能用——否则用户得去摸 `v.data` 这种内部字段。

### 3.3 `std/core/string` 里哪些必须用 nblang 写

**能写成循环的，一律不留原语。** 这不只是省 C 代码：编译器自己天天用这几个函数，它们在 nblang 里跑得通，才算证明了语言够用。

| 导出名 | 用什么写 | 需要的原语 |
|---|---|---|
| `find(s, sub, from)` | 逐字节比较 | `array.len`、`at` |
| `slice` | 转发 | `nb_slice` |
| `character_code(s)` | `at(s, 0)` | `at` |
| `character(n)` | 转发 | `nb_character` |
| `split(s, sep)` | `find` + `slice` 循环 | 上面三个 |
| `parse_int(s)` | 逐字节累积，处理符号与空白，溢出检查 | `array.len`、`at` |
| `to_string(x)` | `type_of` 分派；int 走十进制循环（`character` + `join`），float 调 `to_string_float`，str/null 直通 | `type_of`、`character`、`join`、`nb_to_string_float` |
| `format(tpl, args)` | `args` 是数组。扫 `{}` / `{{` / `}}`，把片段和 `to_string` 的元素攒进数组，一次 `join` | `find`、`slice`、`to_string`、`join` |

**`len` 只有 `std/core/array` 一个来源**（它同时接受 str、arr、rec）。`std/core/string` 内部用 `array.len`，但**不再导出一份**——同一种功能在两个模块里各有一个名字，就是"两种写法"。

`join` 保持原语是**唯一的技术性例外**：它是字符串的唯一构建手段，必须一次分配、一次 `memcpy`。用 nblang 写它就得先有字符串拼接，那就成了"用拼接实现拼接"。

上面每个函数的**边界行为**（`{}` 数与实参不符要 panic、`{{` 转义、`parse_int` 溢出、`to_string` 的 int 负号）在 `01` 与本节都已写死，实现照抄即可，不需要自己发明。

句柄名字：

```nblang
let stdin  = 0;
let stdout = 1;
let stderr = 2;
```

于是日常写法是：

```nblang
let io  = import("std/core/io");
let fs  = import("std/core/fs");

let src  = fs.read_file("a.mud");        ;; 整个文件
let line = io.read_line(io.stdin);       ;; 一行，null 表示没了
let rest = io.read_all(io.stdin);        ;; 剩下全要
let one  = io.read_byte(io.stdin);       ;; 一个字节的码位
```

**`read_line` 的实现需要跨调用保存"读到一半的缓冲"**，用模块级 `var` 做，语言不为此加隐式状态。它的行为写死在上面那张表里：不带换行、EOF 无残留给 `null`、末行无换行仍算一行。

内建类型 `arr` / `str` **只由字面量构造**（`[]`、`[1,2,3]`、`"…"`、`record[…]`），没有 `array.new()` 这类函数式构造——否则同一个东西就有两种写法。想给构造起名字的是**你自己的模块**，例如 `vec.new()`。

### 判定标准：C 有没有

| C 有对应物 | 处理 |
|---|---|
| 有（`long` `double` `char*` `struct` 数组 函数指针 `void*`） | 内建值类型 + 字面量 + runtime 原语 |
| 没有（可增长数组、哈希表、JSON、正则……） | **写成库**，不许进 runtime |

按这条，下面两样必须是库，不能是原语：

| 库 | 为什么不是原语 |
|---|---|
| `std/core/vec` | 可增长数组是 `std::vector`，C 没有 |
| `std/core/map` | 哈希表是 `std::unordered_map`，C 没有 |

两者都用"`record[…]` 包一层 + 定长数组 + 手写增长/散列"实现，**全部是 nblang 代码**。这也顺带把语言自身的表达能力压了一遍：写不出来，说明缺能力，而不是缺原语。

**编译器自己的符号表就用 `std/core/map`。** 这是一条自我检验：如果编译器能用这个库建符号表，它就不是摆设。

### 算术与位运算

| 名 | 符号 | 角色 | 语义 | panic |
|---|---|---|---|---|
| `+` `-` `*` | `nb_add` `nb_sub` `nb_mul` | `value value → value` | 同为 int 则整数回绕；任一 float 则提升 | 非 int/float |
| `/` `%` | `nb_div` `nb_mod` | 同上 | int 则截断除法；`%` 仅 int | 除零、`%` 遇 float |
| `negate` | `nb_negate` | `value → value` | 保持类型 | 非 int/float |
| `&` `\|` `^` | `nb_and` `nb_or` `nb_xor` | `value value → value` | 仅 int | 非 int |
| `~` | `nb_not_bits` | `value → value` | 仅 int | 非 int |
| `<<` `>>` | `nb_shl` `nb_shr` | `value value → value` | 仅 int，移位量 `&63` | 非 int |
| `not` | `nb_not` | `value → value` | 逻辑非，0→1 | 非 int |

### 比较

| 名 | 符号 | 语义 | panic |
|---|---|---|---|
| `<` `<=` `>` `>=` | `nb_lt` `nb_le` `nb_gt` `nb_ge` | 同 int、同 float 或同 str；混合即错 | 类型混合或不可比 |
| `=` `!=` | `nb_eq` `nb_ne` | 值相等：只接受 int / float / str / null | `arr`/`rec`/`function`/`handle` 用了就 panic `use is` |
| `is` `is not` | `nb_is` | 同一性：只接受 arr / rec / function / handle / null | 值类型用了就 panic `is needs reference values` |

### 数据

**定长**是这一节的硬边界：`arr` 对应 C 的数组，长度在构造时确定。**可增长的容器不是原语**，见 §4。

| 名 | 符号 | 角色 | 语义 | panic |
|---|---|---|---|---|
| `filled` | `nb_filled` | `int value → value` | 长度 n 的新数组，每格都是同一个值 | n 为负、非 int |
| `len` | `nb_len` | `value → int` | str 为字节数，arr 为元素数，rec 为字段数 | 其它类型 |
| `at` | `nb_at` | `value value → value` | str → 0..255；arr → 元素 | 越界、负下标、非 int 下标 |
| `set_at` | `nb_set_at` | `value value value → value` | 写数组 | 越界 |
| `slice` | `nb_slice` | `value value value → value` | 半开区间，str 与 arr 都支持 | 越界、`from > to` |
| `field` | `nb_field` | `value value → value` | 键必须是 str | 非 rec、键不存在 |
| `set_field` | `nb_set_field` | `value value value → value` | **只改已有字段**；字段集在 `record[…]` 时确定 | 非 rec、键非 str、键不存在 |
| `has_field` | `nb_has_field` | `value value → int` | 0/1 | 非 rec、键非 str |
| `keys` | `nb_keys` | `value → value` | 字段名数组，插入序 | 非 rec |

`rec` 对应 C 的 `struct`：字段集在构造时定死，`set_field` 不能加新键。**动态键的映射不是原语**，用 `std/core/map` 库，见 §4。

### 字符串

**这一节只剩"nblang 写不出来的部分"。** 模板扫描、查找、切分、整数解析、十进制输出全是纯循环，一律用 nblang 写在 `std/core/string` 里（§3.3），runtime 不留符号。

| 名 | 符号 | 角色 | 语义 | panic |
|---|---|---|---|---|
| `join` | `nb_join` | `arr str → str` | **元素必须都是 str**，一次分配拼完（唯一的高效字符串构建手段） | 非 arr、元素非 str、分隔符非 str |
| `character` | `nb_character` | `int → str` | 0..255 的一个字节 | 越界 |
| `parse_float` | `nb_parse_float` | `str → float` | 可选 `-` 与首尾空白，等价 `strtod` | 格式不符 |
| `to_string_float` | `nb_to_string_float` | `float → str` | `%.17g`（最短往返表示是另一个项目，不做） | 非 float |
| `to_float` | `nb_to_float` | `value → float` | int → float | 非 int/float |
| `to_int` | `nb_to_int` | `value → int` | 向零截断 | NaN、±∞、越界、非数值 |

### 系统

| 名 | 符号 | 角色 | 语义 | panic |
|---|---|---|---|---|
| `file_exists` | `nb_file_exists` | `str → int` | 0/1 | 非 str |
| `read_fd` | `nb_read_fd` | `int int → str` | 一次 `read(2)`，最多读第二个实参那么多字节；返回实际读到的，`""` 表示 EOF | 非 int、负长度、读失败 |
| `write_fd` | `nb_write_fd` | `int str → null` | 写文件描述符 | 非 int、写失败 |
| `open` | `nb_open` | `str int int → int` | `open(2)`：路径、flags、mode；返回 fd | 非 str、打开失败 |
| `close` | `nb_close` | `int → null` | `close(2)` | 非 int、关闭失败 |
| `isatty` | `nb_isatty` | `int → int` | 0/1 | 非 int |
| `environment` | `nb_environment` | `str → value` | 不存在给 `null` | 非 str |
| `arguments` | `nb_arguments` | 0 参 → arr | 不含程序名 | — |
| `exit` | `nb_exit` | `int → 不返回` | 退出 | 非 int |
| `panic` | `nb_panic` | `str → 不返回` | 中止 | 非 str |
| `type_of` | `nb_type_of` | `value → str` | 类型名 | — |

### 路径

**没有路径原语。** 模块名字符集受限（`08-modules.md` §1），路径就是 `目录 + "/" + 名字 + ".mud"`，纯字符串拼接即可。早先设想的 `path_join` / `path_normalize` 是被设计掉的，不是推迟——没有 `.`/`..` 段，就没有需要规范化的东西。

## 4. `std/core` 里能有编译器不知道的东西

关键收益：**组合层用 nblang 写，编译器一无所知**。

```nblang
;; std/core/io.mud
c_header "nbrt.h";                  ;; runtime 符号来自 nbrt，不是 C 库，不写 c_link

let write_fd  = c_bind_func("nb_write_fd",  [int, str], none);
let to_string = c_bind_func("nb_to_string_float", [float], str);

export write_fd, to_string;
```

**runtime 的符号不是 C 库。** 编译器无条件链接 `nbrt`（并把 `-lnbrt` 写进 `.libs`），所以 `std/core` 的绑定模块**不写 `c_link "nbrt"`** ——写了就等于宣称"用户可以自己决定要不要 runtime"。`c_link` 只用于第三方库。

```nblang
;; std/core/io.mud（节选，完整形态见 08-modules.md §8）
let string = import("std/core/string");

let write_fd = c_bind_func("nb_write_fd", [int, str], none);

let say   = lmb (let x) { write_fd(1, string.format("{}\n", [x])) };
let print = lmb (let x) { write_fd(1, string.to_string(x)) };

export say, print;
```

`say` 不是内建，是一个普通的 nblang 函数。想把它绑到 `puts`、想让它输出到 fd 2、想让它带时间戳——改 `.mud` 即可，编译器不动。

## 5. 边界

runtime 的 C 实现里**不许有业务逻辑**：只做类型分派、边界检查、syscall 封装。任何能用 nblang 写的组合逻辑放进 `std/core`。

这条是为了守住"编译器 + runtime 小、标准库大"的形状。反过来一旦 runtime 里开始长东西，自举时就必须把那些东西也搬进 nblang，否则 S1 的 fixpoint 无法成立。