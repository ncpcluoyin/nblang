# C 库绑定标准（冻结 v3.18）

## 0. 目标与边界

**目标**：加一个 C 库只写一个 `.mud` 模块，不改编译器、不手写 C。语言内看过去，它就是一个普通的 `import` 加若干个普通名字。

**边界**：支持 `int` `float` `str` `handle` 与输出缓冲；不支持结构体按值传递、变参 C 函数、函数指针、单精度通道。绑定是**声明**，不是代码。

## 1. 四个关键字

`c_header` `c_link` `c_bind_func` `c_bind_value` 是编译器关键字，不是运行期函数。

| 形式 | 类别 | 作用 |
|---|---|---|
| `c_header "zlib.h";` | 语句 | 生成代码里写一条 `#include`，重复只写一次 |
| `c_link "z";` | 语句 | 记入输出旁的 `<输出>.libs`，由外层脚本交给链接器 |
| `c_bind_value("SEEK_SET", int)` | 表达式 | 求值为该 C 符号/宏的值 |
| `c_bind_func("compress2", [out_bytes, str, int], bytes)` | 表达式 | 求值为一个函数值 |

四者都只在**绑定模块**里使用，普通模块里出现是编译错误。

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
| `int` | `long` | 1（int） |
| `float` | `double` | 1（float） |
| `str` | `const char*, size_t` | 1（str） |
| `value` | `NbVal` | 1（任意值，不检查） |
| `handle` | `void*` | 1（handle） |
| `out_bytes` | `char*, size_t*` | 1（int，作容量） |
| `rest` | `NbVal*, long` | 剩余全部，装成 arr；**必须最后** |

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
| `bytes` | 必须有 `out_bytes` | 缓冲区里写回长度的字节 |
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
;; runtime 符号不是 C 库，不写 c_link
c_header "nbrt.h";

let read_fd  = c_bind_func("nb_read_fd",  [int, int], str);
let write_fd = c_bind_func("nb_write_fd", [int, str], none);

export read_fd, write_fd;
```

## 8. 生成的中间层

每个 `c_bind_func` 生成**两个**静态 C 函数：

```c
/* 做角色转换并调用 C 符号 */
static NbVal nb_c_<mangled>_g<idx>(NbVal *av, int64_t n);

/* 套成闭包 ABI，值 = nb_closure_new(nb_wrap_…, cur, arity) */
static NbVal nb_wrap_<mangled>_g<idx>(NScope *env, NbVal *av, int64_t n);
```

- 必须是两个：`nb_call` 只认 `(NScope*, NbVal*, int64_t)` 这一种 ABI（`09` §3），而 C 符号的实参是散开的。`wrap` 只是个三行适配器，`(void)env; return nb_c_…(av, n);`
- `<mangled>` = 模块名把 `/` 换成 `__`；`<idx>` = **该模块内 `c_bind_func` 的出现顺序**，从 0 起。两个名字共用同一个 `<idx>`。
- `n` 是语言侧实参个数。固定元数不符 → `nb_panic_arity(want, n)`；含 `rest` 时检查下限。
- 名字的编号规则属于**产物确定性**的一部分：`09` §10 的逐字节比对要靠它，两边实现必须一致。

`c_bind_value` 生成一个零参 getter：

```c
static NbVal nb_v_<sanitized>(void);
```

`<sanitized>` = 模块名 + `_` + 绑定名，非 `[A-Za-z0-9_]` 的字符一律换成 `_`。同一模块内同名 binding 只生成一份。

### 8.1 glue 可用的辅助符号

glue **不直接摸 `NbVal` 布局**，只用下列 runtime 接口（都在 `runtime/nbrt.h` 里声明）。这些符号是编译器私有契约，不出现在 `.mud` 里，汇总见 `09` §11。

| 符号 | 用途 |
|---|---|
| `nb_arg_int(NbVal, const char *who)` | 取 int 实参；类型不符 panic `<who>: want int, got <type>` |
| `nb_arg_float(NbVal, const char *who)` | 取 float 实参 |
| `nb_arg_str(NbVal, const char *who, size_t *len)` | 取 str 实参，字节与长度分开给 C |
| `nb_arg_handle(NbVal, const char *who)` | 取 handle；`null` 或已关闭 → panic |
| `nb_handle_or_null(void *)` | `void*` → handle 值，`NULL` 给 `null` |
| `nb_handle_require(void *, const char *who)` | 同上，但 `NULL` → panic `null handle` |
| `nb_scalar_int(int64_t)` / `nb_scalar_float(double)` | 标量返回包成值 |
| `nb_scalar_str(const char *)` | `const char*` → str；`NULL` → panic `null str` |
| `nb_bytes_alloc(int64_t cap)` | `out_bytes` 的 arena 缓冲区 |
| `nb_str_take(char *bytes, int64_t len)` | 缓冲区 + 写回长度 → str，`bytes` 角色用这个 |
| `nb_panic_arity(int64_t want, int64_t got)` | `arity: want N, got M` |
| `nb_panic_status(const char *who, int64_t code)` | `c function <who> failed: <code>` |

中间层的 C 源码由 `nblc` 在生成阶段拼出，与用户代码一起交给 `cc`。**这是整个项目里唯一允许依赖 C 编译器的地方**：S3 之后自己的后端不参与编译 glue，glue 仍由 `cc` 编成 `.o` 再链接。只编 glue，不编用户代码。

## 9. 明确不支持

| 不支持 | 原因 |
|---|---|
| 函数指针作参数 | 语言的函数值与 C 的函数指针不是一回事，要支持得先定回调模型 |
| 结构体按值传递 / 返回 | 需要布局描述语言 |
| 变参 C 函数 | `printf` 一族无法静态校验；语言有 `format` |
| 单精度 `float` 通道 | 只做 fp64，避免两套浮点语义 |
| 在绑定里写表达式或语句 | 绑定是声明，不是代码 |

需要时在本文件登记，走"改设计而不是加特例"的规矩。`05-bootstrap.md` §四 的边界同样适用：**glue 是薄壳，不许塞业务逻辑**。