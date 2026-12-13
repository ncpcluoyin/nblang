;; bind_value_reread.mud — c_bind_value 是惰性绑定：每次求值都重新读 C 符号，
;; 不占槽位、不存快照（01 §3.1、07 §4，v3.32）。
;;
;; 用 errno 区分两种语义：先造 EDOM，再读一次；再造 ERANGE，再读一次。
;;   惰性绑定（实现）：两次读到 33 / 34，不等 → e1 != e2 得 1
;;   槽位快照（错误实现）：两次读到同一个初始化时的值 → 得 0
;; 不打印具体的 33 / 34，避免锁死 libc 常量值。
c_header "errno.h";

let std = import("prelude");
let math = import("std/c/math");
let say = std.say;
let format = std.format;
let errno = c_bind_value("errno", int);

let main = lmb () {
  let d = math.sqrt(-1.0);        ;; 域错误 → EDOM
  let e1 = errno;
  let r = math.pow(10.0, 400.0);  ;; 上溢 → ERANGE
  let e2 = errno;
  ;; 同时用一下 d / r，避免优化把 libm 调用折掉：
  ;; NaN != NaN 是 1，inf == inf 也是 1。
  say(format("{} {} {}", [e1 != e2, d != d, r == r]))
};

export main;