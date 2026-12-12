;; std/c/time.mud — time.h 的标量通道
;;
;; 职责：clock() 的 CPU 计时、difftime() 的秒差、CLOCKS_PER_SEC 常量。
;; 依赖：外部 C 库 time.h（libc）。
;; 对应规范：spec/10-std-c.md §2。
;;
;; 为什么没有 time() / localtime() / strftime()：
;;   * time(time_t *) 需要一个可写指针实参，参数角色集合（07 §2）是封闭的，
;;     没有"指针到整数"的通道；传 0 个实参又和 C 原型不符，编译期就会报错。
;;   * localtime/gmtime 返回 struct tm *，strftime 收 const struct tm *；
;;     结构体布局没有描述语言，07 §9 明确不支持按值传递/返回结构体。
;; 要壁钟时间得先给角色加 out_int（或结构体描述），那是语法级改动；
;; 在那之前 clock()/difftime() 是 time.h 里能安全绑定的全部标量函数。
;;
;; CLOCKS_PER_SEC 是宏，c_bind_value 每次读都重新求值（07 §4）；它的数值
;; 依实现而定（MSVC/UCRT 是 1000，glibc 是 1000000），语言侧不假设具体值。

c_header "time.h";

let clock = c_bind_func("clock", [], int);
let difftime = c_bind_func("difftime", [int, int], float);
let clocks_per_sec = c_bind_value("CLOCKS_PER_SEC", int);

export clock, difftime, clocks_per_sec;