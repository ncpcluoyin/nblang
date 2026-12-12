# `std/c`：外部 C 库绑定（冻结 v3.19）

## 1. 定位

`std/c` 是**规范的一部分**，不是"实现随便"：`08` §7 把它和 `std/core` 并列成两层，而 `06` §2 的三方差分要求同一个 `.mud` 在 stage0 与 S1 上结果一致——带 `c_bind_func` 的用例也在里面。

所以：

- 这六个模块的**导出名与角色**照本文件写，不许改名、不许换角色。
- 增删绑定 = 改规范（改本文件 + `changelog`），不是改实现。
- `std/c` 的**内容**（也就是 glue 的形状）由 `07` §8 规定，两边实现必须产出同一份 C。

`std/c` 不在 `02` §3.1 的验收清单里——那张表管的是 `std/core`。

## 2. 模块清单

### `std/c/math` — libm 的 fp64 通道

```nblang
c_header "math.h";
c_link "m";

let sqrt  = c_bind_func("sqrt",  [float], float);
let pow   = c_bind_func("pow",   [float, float], float);
let floor = c_bind_func("floor", [float], float);
let ceil  = c_bind_func("ceil",  [float], float);
let fabs  = c_bind_func("fabs",  [float], float);

export sqrt, pow, floor, ceil, fabs;
```

`c_link "m"` 是 POSIX 的 libm。Windows 没有 `-lm`，构建脚本要跳过这一项；符号本身在 CRT 里，绑定声明不受影响。

### `std/c/ctype` — 字符分类

```nblang
c_header "ctype.h";

let isalpha = c_bind_func("isalpha", [int], int);
let isdigit = c_bind_func("isdigit", [int], int);
let isalnum = c_bind_func("isalnum", [int], int);
let isspace = c_bind_func("isspace", [int], int);
let isupper = c_bind_func("isupper", [int], int);
let islower = c_bind_func("islower", [int], int);
let toupper = c_bind_func("toupper", [int], int);
let tolower = c_bind_func("tolower", [int], int);

export isalpha, isdigit, isalnum, isspace, isupper, islower, toupper, tolower;
```

**C 只保证谓词返回 0 / 非 0，不保证恰好是 1。** 需要 0/1 时在调用侧归一（`if p != 0 { … }`），别把它当算术量。

`toupper` / `tolower` 的实参必须在 `EOF` 或 `unsigned char` 范围内。

### `std/c/stdio` — 只绑常量

```nblang
c_header "stdio.h";

let seek_set = c_bind_value("SEEK_SET", int);
let seek_cur = c_bind_value("SEEK_CUR", int);
let seek_end = c_bind_value("SEEK_END", int);

export seek_set, seek_cur, seek_end;
```

`c_bind_value` 生成零参 getter，**每次读都重新求值**（`07` §4）。宏和全局变量因此都能用。文件句柄本身由 `std/core/io` 的 `open` / `close` 管，不在这里。

### `std/c/stdlib` — 内存与随机数

```nblang
c_header "stdlib.h";

let malloc = c_bind_func("malloc", [int], handle!);
let free   = c_bind_func("free",   [handle], none);
let rand   = c_bind_func("rand",   [], int);
let srand  = c_bind_func("srand",  [int], none);

export malloc, free, rand, srand;
```

- `malloc` 用 `handle!`：`NULL` 直接 panic `null handle`。
- `free` 命中 `07` §5.1 的关闭类后缀表，调用后该 handle 的内部指针置空，再用即 `closed handle`。
- `rand` 的区间由 C 实现决定（通常 `[0, RAND_MAX]`），语言侧不归一。

### `std/c/time` — time.h 的标量通道

```nblang
c_header "time.h";

let clock = c_bind_func("clock", [], int);
let difftime = c_bind_func("difftime", [int, int], float);
let clocks_per_sec = c_bind_value("CLOCKS_PER_SEC", int);

export clock, difftime, clocks_per_sec;
```

- `clock()` 返回 `clock_t`，角色 `int`：glue 做标量转换。`clock_t` 在 32 位平台可能是 32 位，但值域远小于 2^63，转换不会丢有效值。
- `difftime(time_t, time_t)` 返回 `double`：两个实参都是 `time_t`（整数），角色 `int`；返回角色 `float`。
- `CLOCKS_PER_SEC` 是宏，`c_bind_value` 每次读都重新展开（`07` §4）；数值依实现而定（UCRT 是 `1000`，glibc 是 `1000000`），语言侧不假设具体值。
- **不绑定 `time()` / `localtime()` / `strftime()`**：它们需要一个可写指针（`time_t*`）或 `struct tm*`，而参数角色是封闭集合（`07` §2、§9）。要壁钟时间得先给角色加 `out_int`（或结构体描述），属于语法级改动，不是加绑定能解决的。

### `std/c/zlib` — 压缩与校验

```nblang
c_header "zlib.h";
c_link "z";

let crc32      = c_bind_func("crc32",      [int, str], int);
let compress2  = c_bind_func("compress2",  [out_bytes, str, int], bytes);
let uncompress = c_bind_func("uncompress", [out_bytes, str], bytes);

export crc32, compress2, uncompress;
```

- `crc32` 的 C 返回值是 `uLong`，角色是 **`int`**（标量返回，见 `07` §3）。写成 `value` 会把 8 字节整数当 16 字节 `NbVal` 读，行为未定义。
- `compress2` 的 C 签名是 `(dest, destLen, source, sourceLen, level)`；`out_bytes` 展开成 `(char*, size_t*)`，`str` 展开成 `(const char*, size_t)`，所以语言侧写 `compress2(容量, 源串, 级别)`。第 1 个实参是**你要多大缓冲区**，不是源数据长度。
- 返回角色 `bytes`：缓冲区里写回的 `destLen` 才是有效长度。

## 3. 与 `std/core` 的分界

| | `std/core` | `std/c` |
|---|---|---|
| 绑定什么 | runtime 的 `nb_*` | libc / libz |
| 写不写 `c_link` | **不写**（runtime 无条件链接） | 写，第三方库 |
| 自举链上能否用 | 能 | 不能，S7 之后它们不在了 |
| 接口是否规定 | `02` §3.1 / §3.2 | 本文件 |

往 `std/c` 里加东西不会让语言变强，只会让 S7 多一块债。真正要进语言的能力，得进 `std/core` 用 nblang 写。