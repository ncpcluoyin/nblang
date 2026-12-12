;; std/c/stdlib.mud — 最小的 C 内存 / 随机数绑定
;;
;; 职责：malloc / free / rand / srand。
;; 依赖：外部 C 库 stdlib.h（libc）。
;; 对应规范：02 §2 "std/c = 外部 C 库绑定"；07 §2 的 handle / handle! 角色。
;;
;; malloc 返回 handle!：NULL 视为失败，直接 panic `null handle`（07 §3）。
;; free 收 handle 且返回 none；free 之后 runtime 会把 handle 内部指针置空，
;; 再次使用按 07 的规则 panic closed handle。rand 的返回值区间由 C 实现
;; 决定（通常 [0, RAND_MAX]），语言侧不做归一。

c_header "stdlib.h";

let malloc = c_bind_func("malloc", [int], handle!);
let free   = c_bind_func("free",   [handle], none);
let rand   = c_bind_func("rand",   [], int);
let srand  = c_bind_func("srand",  [int], none);

export malloc, free, rand, srand;