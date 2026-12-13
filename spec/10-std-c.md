# `std/c`：外部 C 库绑定（冻结 v3.22）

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

### `std/c/time` — time.h

```nblang
c_header "time.h";

;; 标量通道
let time           = c_bind_func("time",           [handle], int);     ;; time(null) 取当前时间
let clock          = c_bind_func("clock",          [], int);
let difftime       = c_bind_func("difftime",       [int, int], float);
let mktime         = c_bind_func("mktime",         [handle], int);
let clocks_per_sec = c_bind_value("CLOCKS_PER_SEC", int);

;; struct tm 的通道
let localtime  = c_bind_func("localtime", [int_ptr], handle);   ;; const time_t*
let gmtime     = c_bind_func("gmtime",    [int_ptr], handle);
let tm_alloc   = c_bind_alloc("struct tm");

let tm_sec     = c_bind_field("struct tm", "tm_sec",     int);
let tm_min     = c_bind_field("struct tm", "tm_min",     int);
let tm_hour    = c_bind_field("struct tm", "tm_hour",    int);
let tm_mday    = c_bind_field("struct tm", "tm_mday",    int);
let tm_mon     = c_bind_field("struct tm", "tm_mon",     int);
let tm_year    = c_bind_field("struct tm", "tm_year",    int);
let tm_wday    = c_bind_field("struct tm", "tm_wday",    int);
let tm_yday    = c_bind_field("struct tm", "tm_yday",    int);
let tm_isdst   = c_bind_field("struct tm", "tm_isdst",   int);
let tm_set_sec   = c_bind_field_set("struct tm", "tm_sec",   int);
let tm_set_min   = c_bind_field_set("struct tm", "tm_min",   int);
let tm_set_hour  = c_bind_field_set("struct tm", "tm_hour",  int);
let tm_set_mday  = c_bind_field_set("struct tm", "tm_mday",  int);
let tm_set_mon   = c_bind_field_set("struct tm", "tm_mon",   int);
let tm_set_year  = c_bind_field_set("struct tm", "tm_year",  int);
let tm_set_isdst = c_bind_field_set("struct tm", "tm_isdst", int);

;; 格式化：容量是值，长度取 C 返回值（out_buf + bytes）
let strftime = c_bind_func("strftime", [out_buf, cstr, handle], bytes);

export time, clock, difftime, mktime, clocks_per_sec,
       localtime, gmtime, tm_alloc,
       tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst,
       tm_set_sec, tm_set_min, tm_set_hour, tm_set_mday, tm_set_mon, tm_set_year, tm_set_isdst,
       strftime;
```

```nblang
let tm = localtime(time(null));
io.say(tm_year(tm) + 1900);

;; 造一个"2026-12-13"，mktime 会归一化并返回 time_t
let t = tm_alloc();
tm_set_year(t, 126);        ;; 年份从 1900 起
tm_set_mon(t, 11);          ;; 月份从 0 起
tm_set_mday(t, 13);
let stamp = mktime(t);

;; 格式化到 out_bytes 给的缓冲区
io.write(io.stdout, strftime(64, "%Y-%m-%d", gmtime(stamp)));
```

几条要点：

- **`time_t` 一律当 `int`**。`time(null)` 就够拿壁钟时间，不需要 `out_int`——`time` 的返回值就是它。
- **`localtime` / `gmtime` 用 `int_ptr`**：把一个 `int64_t` 放进 arena 再把地址交给 C，C 只读。返回的 `struct tm*` 指向 libc 的静态区，**下一次调用会被覆盖**——要留住就立刻把字段读出来，或者用 `tm_alloc` + `tm_set_*` 自己拼一份。
- **`mktime` 收的是 `struct tm*` 且会写回**（归一化 `tm_wday` / `tm_yday`）。所以它配 `tm_alloc` 用，而不是配 `localtime` 的返回值——那个是 libc 的静态区，`mktime` 会改它。
- **`strftime` 用 `out_buf` + `bytes`**：`strftime(char*, size_t, const char*, const struct tm*)` 的容量是**值**（不是指针），格式串只认 NUL——所以是 `[out_buf, cstr, handle]`，三个语言实参对四个 C 实参（`out_buf` 展开成两个）。长度取 C 返回值；返回 0 表示装不下，给出的就是空串。

  ```nblang
  io.write(io.stdout, strftime(64, "%Y-%m-%d", gmtime(stamp)));
  ```

  用 `[out_bytes, str, handle]` 会展开成 5 个 C 实参，`cc` 直接报 `too many arguments`。
- `CLOCKS_PER_SEC` 是宏，`c_bind_value` 每次读都重新展开（`07` §4）；数值依实现而定（UCRT 是 `1000`，glibc 是 `1000000`），语言侧不假设具体值。
- `difftime` 的两个实参是 `time_t`（`double` 版本的差），角色 `int`、返回 `float`。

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