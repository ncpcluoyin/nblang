# C 库绑定标准（冻结 v3.15）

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

let crc32 = c_bind_func("crc32", [int, str], value);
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

| 角色 | 含义 |
|---|---|
| `value` | 返回 `NbVal`，原样交给语言，不检查 |
| `int` `float` `str` | 返回 `NbVal` 并**断言**类型，不符即 panic `bad return type` |
| `handle` | 返回 `NbVal`；`NULL` 转成 `null`，其余造 handle |
| `handle!` | 返回 `NbVal`；`NULL` 视为失败，panic `null handle` |
| `status` | C 返回 `long`：0 给 `null`，非 0 panic `failed: 码` |
| `bytes` | 必须有 `out_bytes`；返回缓冲区里写回长度的字节 |
| `none` | 丢弃返回值，给 `null` |

生成的 glue 一律返回 `NbVal`；这些角色只决定 glue 内部怎么解释 C 的返回值，调用点不需要为每个角色写特例。

## 4. 值映射细则

- 语言 `int` ↔ C `long`；语言 `float` ↔ C `double`。没有 32 位与单精度通道，宽度不对就自己换 C 函数。
- 语言 `str` → C `const char*`：运行时在 arena 造一份 **NUL 终止副本**，因为 nblang 的 str 不保证终止。
- **str 内含 `\0` 时传给 C 是 panic**（`embedded nul`）：C 会当截断，静默丢数据比崩溃糟。
- C → 语言 `str` 只发生在 `out_bytes` / `bytes` 路径上，字节原样，允许含 `\0`。
- `handle` 是独立值类型（tag 6）。只能由 `c_bind_func` 产生、只能作为 `c_bind_func` 绑定的函数的实参；不能 `field`、不能比较大小，只能 `is` / `is not`。
- **`c_bind_value` 是每次读，不是快照。** `let errno = c_bind_value("errno", int);` 每次用到 `errno` 都重新读那个全局变量。

## 5. 生命周期

- **没有终结器，没有 GC。** 句柄必须由 C 侧提供的 close 函数显式关。
- glue 在 close 之后把内部指针置空，再次关或使用 → panic `closed handle`。
- 缓冲区归 arena，永不释放，不存在 use-after-free。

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
;; std/c/io.mud — 最小输出层
c_header "unistd.h";
c_link "nbrt";

let write_fd = c_bind_func("nb_write_fd", [int, str], none);

export write_fd;
```

## 8. 生成的中间层

每个 `c_bind_func` 生成一个静态 C 函数，签名固定：

```c
static NbVal nb_c_zlib_compress(NbVal *a, long n);
```

- `n` 是语言侧实参个数，供参数个数检查；不符 → panic `arity`。
- 角色类型不符 → panic，消息带绑定名。
- 中间层只依赖 `runtime.h` 的公开接口，不直接摸 `NbVal` 内部布局。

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