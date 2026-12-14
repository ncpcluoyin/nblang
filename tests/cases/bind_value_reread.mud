;; bind_value_reread.mud — c_bind_value 是惰性绑定：每次求值都重新读 C 符号，
;; 不占槽位、不存快照（01 §3.1、07 §4，v3.32）。
;;
;; 用 errno 区分两种语义：先造一个错误，读一次；再造另一个错误，再读一次。
;;   惰性绑定（实现）：两次读到不同的值 → e1 != e2 得 1
;;   槽位快照（错误实现）：两次读到同一个初始化时的值 → 得 0
;;
;; 造错用 strtol：C 标准**强制**它在溢出时置 ERANGE、基数非法时置 EINVAL
;; （7.22.1）。早先这里用 libm 的 sqrt/pow，但 C 标准并不要求数学函数置
;; errno——glibc 会置，bionic（Android/Termux）不置，用例会假红。
;; 不打印具体数值（2 / 9 / 22 / 34 各平台不同），避免锁死 libc 常量。
c_header "errno.h";
c_header "stdlib.h";

let std = import("prelude");
let say = std.say;
let format = std.format;

let errno = c_bind_value("errno", int);
let strtol = c_bind_func("strtol", [cstr, handle, int], int);

let main = lmb () {
  ;; 溢出 → ERANGE；实参走 return 值（非字面量），避免编译器把调用折掉。
  let big = strtol("999999999999999999999999999", null, 10);
  let e1 = errno;
  ;; 基数非法 → EINVAL
  let zero = strtol("10", null, 99);
  let e2 = errno;
  say(format("{} {} {}", [e1 != e2, big > 0, zero == 0]))
};

export main;
