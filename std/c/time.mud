;; std/c/time.mud — time.h（spec/10-std-c.md §2）
;;
;; 标量通道 + struct tm 通道。struct tm 的字段读写走 c_bind_field /
;; c_bind_field_set，类型名与字段名原样交给 C，偏移由 cc 算（07 §4.1）。
;;
;; 注意：
;;   * time_t / clock_t 一律当 int（int64_t 搬运）。
;;   * localtime / gmtime 的返回值指向 libc 静态区，下一次调用会被覆盖。
;;   * mktime 会写回收到的 struct tm，所以配 tm_alloc 用，别配 localtime。
;;   * CLOCKS_PER_SEC 是宏，c_bind_value 每次读都重新展开。
;;
;; ── strftime 为什么没绑（规范 10 §2 的那条与本文件不同）────────────────
;; C 原型是：
;;
;;     size_t strftime(char *s, size_t max, const char *format,
;;                     const struct tm *tm);
;;
;; 现有角色表（07 §2）表达不了它：
;;   * 容量是**值** size_t，而 out_bytes 展开成 (char *, size_t *)（写回长度
;;     用），多一个指针；
;;   * format 是**单个** const char *，而 str 展开成 (const char *, size_t)，
;;     多一个长度实参。
;; 按 10 §2 写的 [out_bytes, str, handle] 会生成 5 个 C 实参，strftime 只要
;; 4 个，cc 直接报错（too many arguments）。07 §9 又禁止手写 C shim，所以
;; stage0 先不导出 strftime；等规范补出 "char*, size_t 值 + 裸 const char*"
;; 的角色（或 bytes 用 C 返回长度）再绑。

c_header "time.h";

;; 标量通道
let time           = c_bind_func("time",           [handle], int);
let clock          = c_bind_func("clock",          [], int);
let difftime       = c_bind_func("difftime",       [int, int], float);
let mktime         = c_bind_func("mktime",         [handle], int);
let clocks_per_sec = c_bind_value("CLOCKS_PER_SEC", int);

;; struct tm 的通道
let localtime  = c_bind_func("localtime", [int_ptr], handle);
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

export time, clock, difftime, mktime, clocks_per_sec,
       localtime, gmtime, tm_alloc,
       tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst,
       tm_set_sec, tm_set_min, tm_set_hour, tm_set_mday, tm_set_mon, tm_set_year, tm_set_isdst;