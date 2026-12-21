;; std/c/stdlib.mud — 最小的 C 内存 / 随机数绑定（spec/10-std-c.md §2）
;;
;; 职责：malloc / free / rand / srand。
;; 依赖：外部 C 库 stdlib.h（libc）。
;; 对应规范：10 §2 的 stdlib 一节；handle / handle! 见 07 §3，关闭类后缀表
;; 见 07 §5.1。
;;
;; malloc 返回 handle!：NULL 视为失败，直接 panic `null handle`（07 §3）。
;; free 命中 07 §5.1 的关闭类后缀表：调用后 runtime 把 handle 内部指针置空，
;; 再次使用 panic `closed handle`。rand 的返回值区间由 C 实现决定
;; （通常 [0, RAND_MAX]），语言侧不做归一。

c_header "stdlib.h";

let malloc = c_bind_func("malloc", [int], handle!);
let free   = c_bind_func("free",   [handle], none);
let rand   = c_bind_func("rand",   [], int);
let srand  = c_bind_func("srand",  [int], none);

export malloc, free, rand, srand;