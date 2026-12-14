# C 库绑定标准（冻结 v3.33）

## 0. 目标与边界

**目标**：加一个 C 库只写一个 `.mud` 模块，不改编译器、不手写 C。语言内看过去，它就是一个普通的 `import` 加若干个普通名字。

**边界**：标量走 `int` / `float` / `str`，任何指针走 `handle`，聚合类型通过 `handle` + `c_bind_field` / `c_bind_alloc` **间接**操作。不支持结构体按值传递、`union`、位域、变参 C 函数、函数指针、单精度通道。绑定是**声明**，不是代码。

**一条贯穿全篇的原则：编译器不需要知道任何 C 类型的布局。** 凡是需要 `sizeof` 或字段偏移的地方，都把类型名原样拼进生成的 C，让 `cc` 去算（§4.1 末）。

## 1. 绑定形式

`c_header` `c_link` 是编译器关键字，`c_bind_*` 是表达式。

| 形式 | 类别 | 求值为 | 生成的 C |
|---|---|---|---|
| `c_header "zlib.h";` | 语句 | — | 一条 `#include`，重复只写一次 |
| `c_link "z";` | 语句 | — | 记入 `<输出>.libs`，由外层脚本交给链接器 |

**`.libs` 的格式**：每行一个链接项，带 `-l` 前缀、`\n` 结尾。**第一行固定是 `-lnbrt`**，其余按 `09` §8 的顺序（模块初始化顺序 + 模块内源码顺序，去重保首次）。

`.libs` 里的 `nbrt` 是**逻辑名**：runtime 实际可能拆成多个 `.o` 或一个静态库（`02` §3），由外层脚本用一个同名的归档或一组目标文件满足它。`.libs` 不随 runtime 的物理划分变化。

**`-o` 缺省时（产物写 stdout）不生成 `.libs`**——没有"输出旁"可放。此时若用到第三方库，编译器往 stderr 打一条 `note` 列出需要的 `-l` 项（不含 `nbrt`，构建脚本总会单独链它）。要机读链接信息就用 `-deps`。
| `c_bind_value("SEEK_SET", int)` | 表达式 | 该 C 符号/宏的值 | 零参 getter |
| `c_bind_func("compress2", [out_bytes, str, int], bytes)` | 表达式 | 函数值 | 角色转换 + 调用 |
| `c_bind_field("struct tm", "tm_year", int)` | 表达式 | **1 参**函数值：`handle → 值` | `((struct tm *)h->p)->tm_year` |
| `c_bind_field_set("struct tm", "tm_year", int)` | 表达式 | **2 参**函数值：`(handle, 值) → null` | 同上，赋给字段 |
| `c_bind_deref("time_t", int)` | 表达式 | **1 参**函数值：`handle → 值` | `*(time_t *)h->p` |
| `c_bind_deref_set("time_t", int)` | 表达式 | **2 参**函数值：`(handle, 值) → null` | 同上，赋给目标 |
| `c_bind_alloc("struct stat")` | 表达式 | **0 参**函数值：`→ handle` | arena 里分配 `sizeof(T)` 并清零 |

**核心约定：凡是带 C 类型名的形式，类型名与字段名都原样拼进生成的 C 表达式，由 `cc` 计算布局与偏移。**

编译器因此不需要任何布局知识——它不认识 `struct tm`，只知道要把 `"struct tm"` 这个字符串放进括号里。这是整套绑定能覆盖任意 C 结构体的唯一原因，也是它不受 `offsetof` 表、平台 ABI 影响的原因。

类型名必须是某个 `c_header` 已经**完整声明**的，否则 `cc` 编译期报错。这是有意的：错误按 C 的错误暴露在编译期，不在运行期。

**`c_bind_*` 是普通表达式，任何模块、任何位置都能写。** 语言不为它开特例：它和 `f(a, b)` 一样是个调用表达式，出现在哪儿都合法。`c_header` / `c_link` 是**顶层语句**，与其他顶层指令一样在扫描期被消费（`08` §4），不进运行时。

> 早先那条"只能在绑定模块里用，普通模块里出现是编译错误"已删除。它没法实现：编译器凭什么判断一个模块算不算"绑定模块"？只能靠路径约定，而那就是一条"名字→语义"的暗规则，与全项目的原则冲突。

由此多出一条**确定性要求**：所有可达模块的 `c_header` 与 `c_link` 取并集后，顺序按**模块初始化顺序**（`09` §7），模块内按源码出现顺序，去重保留首次。两份实现必须一致，否则 `#include` 与 `.libs` 的顺序会飘，`09` §10 的逐字节比对就过不了。

实际使用上仍然建议把 FFI 收在单独模块里（`std/c` 就是这么做的），但那只是**约定**，`03` 里那样组织是为了让"哪些文件碰 C"一眼可见，不是语言规则。

`c_bind_*` 是表达式，所以绑定一律走 `let`，与语言其余部分一致：

```nblang
;; lib/z.mud
c_header "zlib.h";
c_link "z";

let crc32 = c_bind_func("crc32", [int, str], int);
let compress = c_bind_func("compress2", [out_bytes, str, int], bytes);
let seek_set = c_bind_value("SEEK_SET", int);

export crc32, compress, seek_set;
```

```nblang
;; main.mud
let io = import("std/core/io");
let z  = import("z");

io.say(z.crc32(0, "hello"));
let packed = z.compress(source, 9, 6);       ;; 容量自己给，见 §2 的 out_bytes
io.say(array.len(packed));
```

## 2. 参数角色

方括号里逐个列出，每个角色对应一个固定的 C 类型，没有第二种解释。

| 角色 | C 侧实际传的 | 语言侧占几个实参 |
|---|---|---|
| `int` | `int64_t` | 1（int） |
| `float` | `double` | 1（float） |
| `str` | `const char*, size_t` | 1（str） |
| `cstr` | `const char*` | 1（str） |
| `value` | `NbVal` | 1（任意值，不检查） |
| `handle` | `void*`（`null` 传 `NULL`） | 1（handle） |
| `out_bytes` | `char*, size_t*` | 1（int，作容量） |
| `out_buf` | `char*, size_t` | 1（int，作容量） |
| `int_ptr` | `int64_t*`，指向 arena 里的临时 | 1（int） |
| `float_ptr` | `double*`，同上 | 1（float） |
| `rest` | `NbVal*, int64_t` | 剩余全部，装成 arr；**必须最后** |

**`str` 与 `cstr` 的区别只有一个：要不要顺带一个长度。**

- `str` → `(const char*, size_t)`，给 buffer-aware 的 API：`write(2)`、`compress2`、`memcpy` 一类。
- `cstr` → `const char*`，给只认 NUL 终止的 API：`fopen` 的路径、`strftime` 的格式串、`stat` 的路径。

两者都要求 C 看到的是一份 **NUL 终止副本**，都按 `embedded nul` 规则在 str 内含 `\0` 时 panic（§4）。选错角色的后果是 `cc` 报 `too many arguments` 或 `too few`——编译期就暴露。

**`out_bytes` 与 `out_buf` 的区别是容量怎么传。**

- `out_bytes` → `(char*, size_t*)`：容量走指针，C 通过它**写回**实际长度（`compress2`）。
- `out_buf` → `(char*, size_t)`：容量是**值**，C 自己清楚写了多少，通过**返回值**报出来（`strftime`、`snprintf`）。

`int_ptr` / `float_ptr` 的语义：取一个标量实参，在 arena 里放一份，把它的地址交给 C。

**它们只有只读语义。** C 若通过这个指针写回，语言侧看不到——要拿到 C 写回的值，必须自己 `c_bind_alloc` 一块内存并用 `c_bind_deref` 读（§4.1）。这条限制是刻意的：借出去的临时量与"我持有的对象"必须能分辨，否则"谁持有这块内存"就说不清了。

`out_bytes` 是唯一一个"一个语言实参换两个 C 实参"的角色，语义是：

1. 从语言侧取一个 `int` 作容量；
2. 在 arena 里分配这么多字节；
3. 把容量与指针分别交给 C 的 `size_t*` 与 `char*`；
4. C 返回后，用写回的 `size_t` 作长度，构造一个**借用该 arena 内存**的 str。

因为没有 GC 也没有 free，借用是安全的：缓冲区活到进程结束。

**最多一个 `out_bytes`。**

## 3. 返回角色

**参数侧是标量转换，返回侧也是标量转换。** 只有 `value` 一个角色走 `NbVal` 通道；其余角色描述的是"C 函数实际返回什么标量"，由 glue 包成值。

| 角色 | C 侧返回 | 语言侧得到 |
|---|---|---|
| `int` | `int64_t` | int 值 |
| `float` | `double` | float 值 |
| `str` | `const char*`（NUL 终止） | str；`NULL` → panic `null str` |
| `handle` | `void*` | `NULL` → `null`，其余造 handle |
| `handle!` | `void*` | `NULL` → panic `null handle` |
| `status` | `int64_t`：0 成功 | 0 → `null`；非 0 → panic `c function <符号> failed: <码>` |
| `bytes` | 缓冲区里的有效字节 | 长度来源按参数角色定：有 `out_bytes` 就取它写回的 `size_t`；只有 `out_buf` 就取 **C 的返回值**（<0 当 0，>容量按容量截断）；两者都没有是**绑定期编译错误** |
| `none` | `void` | `null` |
| `value` | `NbVal` | 原样交给语言，不检查 |

`value` 只用于绑定**本身就返回 `NbVal`** 的 C 函数（nbrt 自己的函数）。绑 libc / libz 一律用标量角色——`crc32` 返回 `uLong`，角色就是 `int`，写成 `value` 会让 glue 把一个 8 字节整数当 16 字节 `NbVal` 解读。

`handle` 与 `handle!` 的区别只在 `NULL` 的处理；想要"失败就崩"用后者。

生成的 glue 一律返回 `NbVal`；角色只决定 glue 内部怎么解释 C 的返回值，调用点不需要为每个角色写特例。

## 4. 值映射细则

- 语言 `int` ↔ C `int64_t`；语言 `float` ↔ C `double`。**不用 `long`**：Windows 上 `long` 是 32 位，而语言的 `int` 是 64 位，宽度不对会静默截断。没有 32 位与单精度通道，宽度不对就自己换 C 函数。
- 语言 `str` → C `const char*`：运行时在 arena 造一份 **NUL 终止副本**，因为 nblang 的 str 不保证终止。
- **str 内含 `\0` 时传给 C 是 panic**（`embedded nul`）：C 会当截断，静默丢数据比崩溃糟。
- C → 语言 `str` 只发生在 `out_bytes` / `bytes` 路径上，字节原样，允许含 `\0`。
- `handle` 是独立值类型（tag 6）。只能由 `c_bind_func` 产生、只能作为 `c_bind_func` 绑定的函数的实参；不能 `field`、不能比较大小，只能 `is` / `is not`。
- **`c_bind_value` 是每次读，不是快照。** `let errno = c_bind_value("errno", int);` 每次用到 `errno` 都重新读那个全局变量。
- **为什么写 `int64_t` 而不是 `long long`**：`int64_t` 是"恰好 64 位、无填充位"，`long long` 只保证"**至少** 64 位"。整数的回绕、`>>` 算术右移、移位量 `&63`（`01` §7.1）全部建立在"恰好 64 位"上，所以规范必须能断言宽度。`long long` 表达不了这个断言。
- 实现里如果为了配 `%lld` 而用 `long long`，必须静态断言它与 `int64_t` 等宽（`_Static_assert(sizeof(long long) == sizeof(int64_t))`），并且**不得**在同一个 ABI 里混用两种拼写。

## 4.1 指针、结构体与内存

C 的类型谱系在语言这一侧只有两个落点：**标量**（`int` / `float` / `str`）和**不透明指针**（`handle`）。中间那些东西——`struct tm`、`time_t`、`size_t`、`FILE*`——全部归到这两类：

| C 的类型 | 语言侧 |
|---|---|
| `time_t` `clock_t` `size_t` `ssize_t` `off_t` `pid_t` `mode_t` `uLong` … 各种整数别名 | `int`（按 `int64_t` 搬运；无符号量按二补数解释） |
| `double` `float` | `float`。**没有单精度通道**，`float` 类型的 C 函数要么换 `double` 版本，要么自己包 |
| `char*` | `str`（传参）或 `const char*` 返回 |
| 任何 `T*` / `void*` | `handle` |
| `struct T` **按值** | **不支持**，见 §9 |

`handle` 内部就是 `void*`。它可以参与 `is` / `is not`，不能 `field`、不能比较大小、不能算术。

### 读和写不透明指针指向的东西

四种形式，配上 `c_bind_alloc` 就覆盖了几乎全部 C API：

```nblang
;; std/c/time.mud
c_header "time.h";

let time      = c_bind_func("time",      [handle], int);      ;; time(NULL)
let localtime = c_bind_func("localtime", [int_ptr], handle);  ;; const time_t*

let tm_year   = c_bind_field("struct tm", "tm_year", int);
let tm_mon    = c_bind_field("struct tm", "tm_mon",  int);
let tm_isdst  = c_bind_field("struct tm", "tm_isdst", int);
let set_year  = c_bind_field_set("struct tm", "tm_year", int);
let mktime    = c_bind_func("mktime", [handle], int);

let stat_buf  = c_bind_alloc("struct stat");                  ;; arena 分配的 sizeof(struct stat)
let stat_call = c_bind_func("stat", [cstr, handle], status);   ;; 路径只认 NUL，用 cstr
let st_size   = c_bind_field("struct stat", "st_size", int);
```

```nblang
let tm  = localtime(time(null));
io.say(tm_year(tm) + 1900);

let buf = stat_buf();                 ;; 每次调用都是新的一块
stat_call("a.mud", buf);
io.say(st_size(buf));
```

几条规则：

- **`c_bind_alloc` 每次求值都新分配一块**，内容清零。它返回的是 `handle`，可以反复传给 C。
- **`c_bind_field` 对所有字段类型都通用**：标量字段用 `int` / `float`，指针字段用 `handle`（此时表达式是字段本身，要求字段类型是指针），`char[N]` 字段用 `str`（数组退化成 `char*`，要求 NUL 终止）。
- **`c_bind_field_set` 与 `c_bind_deref_set` 写入后返回 `null`**，不返回旧值——"返回旧值"会让语言侧多一种语义，而没人需要它。
- **别名是允许的**：`c_bind_field("struct X", "inner", handle)` 若 `inner` 是结构体字段（不是指针），需要取地址，用 `c_bind_field` 的指针字段形态做不到——这种情况用 `c_bind_field` 读**值**，或者改用 `c_bind_func` 绑一个 C 侧已经存在的 getter。
- **谁的指针谁负责**：`c_bind_alloc` 的内存归 arena，永不释放；`malloc` 的内存归 `free`。混用会坏。
- 悬垂 `handle` 与 `9.3` 的其他情形一样，不在保证范围内。

### 为什么不给编译器布局知识

`c_bind_field("struct tm", "tm_year", int)` 生成的是：

```c
((struct tm *)h->p)->tm_year
```

偏移量由 `cc` 在编译 glue 时算出来。所以：

- 编译器**不认识** `struct tm`，它只是把字符串塞进括号；
- 换平台、换 libc、结构体加字段，`.mud` 侧一个字都不用改；
- 也不需要 `offsetof` 表、布局描述语言、字段顺序约定。

代价是**类型名必须拼对**，而且必须被某个 `c_header` 完整声明过。拼错的后果是 `cc` 编译期报错，不是运行期崩溃——这是对的。

## 5. 生命周期

- **没有终结器，没有 GC。** 句柄必须由 C 侧提供的 close 函数显式关。
- glue 在 close 之后把内部指针置空，再次关或使用 → panic `closed handle`。
- 缓冲区归 arena，永不释放，不存在 use-after-free。

### 5.1 "关闭类"符号表

glue 要能知道"这次调用之后句柄就废了"，而绑定声明里没有这个信息。当前判据是**符号名的最后一段**：

```
close  fclose  pclose  closedir  free  munmap  destroy  release
```

命中时，glue 在该 handle 实参被调完之后把它的内部指针置空（生成代码里是 `<var>->p = NULL;`），之后的任何使用都走 `closed handle`。

**这是全项目唯一一处"按符号名决定语义"的地方**，与"编译器里没有名字→语义的表"直接冲突。它被保留是因为替代方案都要改 `c_bind_func` 的形状（加一个显式标记），而那个改动会波及全部绑定。登记为**已知债务**：真要还的时候，做法是给参数角色加一个 `handle_out` 之类，而不是扩这张表。

表外的名字（`unlink`、`remove` 之类）不会置空——它们释放的不是句柄背后的对象，或者本来就该由调用方负责。

## 6. 悬垂 handle

`handle` 背后是 C 的裸指针。C 侧自己销毁了对象、语言侧仍持有 handle，再送进 C 就是 use-after-free，以 SIGSEGV 收场。这打破了"野指针不存在"的说法，因此在 `01-semantics.md` §9.3 里与栈溢出、OOM kill 并列为**不在保证范围内的故障**。

防不住，只能靠约定：库给了 close 就用 close，不要调那些会内部销毁对象的 API。

## 7. 示例

```nblang
;; lib/m.mud — 数学库
c_header "math.h";
c_link "m";

let sqrt  = c_bind_func("sqrt",  [float], float);
let pow   = c_bind_func("pow",   [float, float], float);
let floor = c_bind_func("floor", [float], float);

export sqrt, pow, floor;
```

```nblang
;; std/core/io.mud — runtime 原语绑定（节选）
;; runtime 符号不是 C 库：不写 c_link，也不写 c_header
let read_fd  = c_bind_func("nb_read_fd",  [int, int], str);
let write_fd = c_bind_func("nb_write_fd", [int, str], none);

export read_fd, write_fd;
```

**绑 runtime 符号既不需要 `c_link` 也不需要 `c_header`。** 编译器无条件链接 `nbrt`，并且把 `runtime/nbrt.h` 的声明块原样嵌进产物（`09` §8），所以写 `c_header "nbrt.h"` 只会额外要求 `cc -I runtime`。`c_header` 留给真正的外部头文件。

## 8. 生成的中间层

每个 `c_bind_func` 生成**一个**静态 C 函数，签名直接就是闭包 ABI：

```c
/* 做角色转换并调用 C 符号；值是 nb_closure_new(nb_c_…, cur, arity) */
static NbVal nb_c_<mangled>_g<idx>(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    ...
}
```

- v3.39 之前是两个函数：`nb_c_…(NbVal *av, int64_t n)` 做角色转换，外面再套一个 `(void)env; return nb_c_…(av, n);` 的三行 `nb_wrap_…`。适配层唯一的作用是凑 `(NScope*, NbVal*, int64_t)` 这个 ABI（`09` §3），代价是**每次调 std 原语多一趟调用**（v3.38 的 profile：`nb_wrap_*` 合计 8%）。现在 glue 自己就带 `NScope *env` 形参（用不上，`(void)env` 掉），wrap 层删除。
- `<mangled>` 同 `09` §3 的单射规则（`_`→`_U`，`/`→`_S`）；`<idx>` = **该模块内全部 `c_bind_func` / `c_bind_field` / `c_bind_field_set` / `c_bind_deref` / `c_bind_deref_set` / `c_bind_alloc` 按源码位置升序（行、列）编号**，从 0 起，共用一个计数器。两个名字共用同一个 `<idx>`。
- 用**源码位置**而不是"降级顺序"定编号：写在 `lmb` 函数体里的绑定，降级时机与写出位置不一致，按位置排才与实现策略无关。
- `n` 是语言侧实参个数。固定元数不符 → `nb_panic_arity(want, n)`；含 `rest` 时检查下限。
- 名字的编号规则属于**产物确定性**的一部分：`09` §10 的逐字节比对要靠它，两边实现必须一致。

`c_bind_value` 单独用另一种命名，不占 `<idx>`：

```c
static NbVal nb_v_<sanitized>(void);
```

`<sanitized>` = 模块名 + `_` + 绑定名，非 `[A-Za-z0-9_]` 的字符一律换成 `_`。同一模块内同名 binding 只生成一份。

### 8.1 glue 可用的辅助符号

glue **不直接摸 `NbVal` 布局**，只用下列 runtime 接口（都在 `runtime/nbrt.h` 里声明）。这些符号是编译器私有契约，不出现在 `.mud` 里，汇总见 `09` §11。

| 符号 | 用途 |
|---|---|
| `nb_arg_int(NbVal, const char *who)` | 取 int 实参；类型不符 panic `<who>: want int, got <type>`。`<who>` 由 glue 填 `c_bind_func` 的符号实参 |
| `nb_arg_float(NbVal, const char *who)` | 取 float 实参 |
| `nb_arg_str(NbVal, const char *who, size_t *len)` | 取 str 实参，字节与长度分开给 C |
| `nb_arg_handle(NbVal, const char *who)` | 取 handle；`null` 给内部指针为 `NULL` 的 handle（**不 panic**，`time(null)` 靠它）；已关闭 → panic `closed handle` |
| `nb_handle_or_null(void *)` | `void*` → handle 值，`NULL` 给 `null` |
| `nb_handle_require(void *, const char *who)` | 同上，但 `NULL` → panic `null handle` |
| `nb_handle_from(void *)` | 裸指针 → handle 值，**不检查 NULL**（`c_bind_alloc` 用） |
| `nb_scalar_int(int64_t)` / `nb_scalar_float(double)` | 标量返回包成值 |
| `nb_scalar_str(const char *)` | `const char*` → str；`NULL` → panic `null str` |
| `nb_bytes_alloc(int64_t cap)` | `out_bytes` 的 arena 缓冲区 |
| `nb_arena_zero(int64_t n)` | arena 分配并清零，`c_bind_alloc` 用 |
| `nb_str_take(char *bytes, int64_t len)` | 缓冲区 + 写回长度 → str，`bytes` 角色用这个 |
| `nb_panic_arity(int64_t want, int64_t got)` | `arity: want N, got M` |
| `nb_panic_status(const char *who, int64_t code)` | `c function <who> failed: <code>` |

### 8.2 字段 / 分配 / 解引用 的 glue

除了 `c_bind_func`，其余五种形式各自有固定的生成形状。`T` 与 `f` 是 `.mud` 里写的字符串，**原样**拼进去。

| 形式 | `nb_c_…` 体（去掉 arity 检查） |
|---|---|
| `c_bind_field(T, f, int)` | `return nb_scalar_int((int64_t)(((T *)h->p)->f));` |
| `c_bind_field(T, f, float)` | `return nb_scalar_float((double)(((T *)h->p)->f));` |
| `c_bind_field(T, f, handle)` | `return nb_handle_or_null((void *)(((T *)h->p)->f));` |
| `c_bind_field(T, f, str)` | `return nb_scalar_str((const char *)(((T *)h->p)->f));` |
| `c_bind_field_set(T, f, int)` | `((T *)h->p)->f = nb_arg_int(av[1], …); return nb_null();` |
| `c_bind_deref(T, int)` | `return nb_scalar_int((int64_t)(*(T *)h->p));` |
| `c_bind_deref_set(T, int)` | `*(T *)h->p = nb_arg_int(av[1], …); return nb_null();` |
| `c_bind_alloc(T)` | `return nb_handle_from(nb_arena_zero(sizeof(T)));` |

写字段时的右侧一律先经 `nb_arg_*` 取出标量，再让 C 隐式转换成字段类型——**不做宽度校验**（§9）。

中间层的 C 源码由 `nblc` 在生成阶段拼出，与用户代码一起交给 `cc`。**这是整个项目里唯一允许依赖 C 编译器的地方**：S3 之后自己的后端不参与编译 glue，glue 仍由 `cc` 编成 `.o` 再链接。只编 glue，不编用户代码。

## 9. 明确不支持

| 不支持 | 原因 |
|---|---|
| 函数指针作参数 | 语言的函数值与 C 的函数指针不是一回事，要支持得先定回调模型 |
| 结构体按值传递 / 返回 | 只能通过 `handle` 间接操作。按值要定义拷贝语义与大小，语言侧没有这个概念 |
| 布局描述语言 / `offsetof` 表 | 偏移量交给 `cc` 算（§4.1 末）。写进 `.mud` 就成了平台相关的常量 |
| `union` 与位域 | 读法依实现而定，跨平台不可移植 |
| 变参 C 函数 | `printf` 一族无法静态校验；语言有 `format` |
| 单精度 `float` 通道 | 只做 fp64，避免两套浮点语义 |
| 宽度校验 | 字段是 `int32` 而语言给 64 位值时静默截断，与 C 自己的行为一致。要精确控制就在 C 侧换类型 |
| 在绑定里写表达式或语句 | 绑定是声明，不是代码 |
| 手写 C shim | 违反"绑定即声明"，S7 之后要全部重写 |

需要时在本文件登记，走"改设计而不是加特例"的规矩。`05-bootstrap.md` §四 的边界同样适用：**glue 是薄壳，不许塞业务逻辑**。