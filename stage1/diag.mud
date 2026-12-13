;; stage1/diag.mud — 诊断消息与退出：stage1 版的 messages.py（spec/04-interfaces.md §6、§7）
;;
;; 为什么单独一个模块：词法、语法、模块扫描都会报错，但谁都不该直接写
;; stderr，也不该自己决定退出码。出口只留在这里，S1 之后才不用回头改各模块。
;;
;; 契约（与 stage0 对齐，见 04 §7）：
;;   * 用户源码有问题      -> error() / error_at()：写 "error: ..."，退出 1；
;;   * 命令行用错（04 §8） -> usage_error()：写 "error: ..."，退出 2；
;;   * 功能尚未实现        -> not_implemented()：写 "error: <what> is not
;;                            implemented yet"，退出 2（stage0 对 -S 就是这样）；
;;   * 编译器自身 bug      -> panic()：写 "panic: ..."，退出 2。panic 是
;;                            assert，读起来必须是"走到这里说明 stage1 有 bug"；
;;   * -V 调试信息         -> set_debug() / debug()，写 stderr，不影响 stdout
;;                            快照（tests/run.py 只比对 stdout）。
;;
;; 与 stage0 的差别：stage0 累积错误数、最后统一退出；语言层没有异常，这里按
;; 01 §9 "失败即中止"走 fail-fast，第一条错误就直接退出。
;;
;; TODO：stage0 在 stderr 是终端时给级别上色（messages.py 的 paint），S1 收尾
;;       时再补；快照测试都重定向，颜色不影响比对。

let io     = import("std/core/io");
let string = import("std/core/string");

;; 消息前缀里的程序名，固定 "nblc"（04 §8：stage1 的可执行文件也叫这个名字）。
let PROG = "nblc";

;; -V 开关。模块级 var 只放这一处状态：03 §7 要求初始化只建绑定，这里确实
;; 只是一个开关，没有副作用。
var __debug = 0;

let set_debug = lmb (let flag) {
  __debug = flag
};

let debugging = lmb () {
  __debug
};

;; 写一行 "nblc: <level>: <msg>"。消息一律走 stderr，从不进 stdout。
let __emit = lmb (let level, let msg) {
  io.write(io.stderr, PROG);
  io.write(io.stderr, ": ");
  io.write(io.stderr, level);
  io.write(io.stderr, ": ");
  io.write(io.stderr, msg);
  io.write(io.stderr, "\n")
};

;; -V 调试信息；没开就什么都不做。
let debug = lmb (let msg) {
  if __debug == 1 { __emit("debug", msg) }
};

;; 用户源码错误（没有位置信息时用这个）。
let error = lmb (let msg) {
  __emit("error", msg);
  io.exit(1)
};

;; 带位置的用户源码错误：`<file>:<line>:<col>: error: <msg>`（04 §6）。
let error_at = lmb (let file, let line, let col, let msg) {
  io.write(io.stderr,
           string.format("{}:{}:{}: error: {}\n", [file, line, col, msg]));
  io.exit(1)
};

;; 命令行用法错误（04 §8：退出码 2）。
let usage_error = lmb (let msg) {
  __emit("error", msg);
  io.exit(2)
};

;; 尚未实现的功能：S1 骨架里各阶段用它占位。
let not_implemented = lmb (let what) {
  __emit("error", string.format("{} is not implemented yet", [what]));
  io.exit(2)
};

;; 编译器自身不变量被打破（04 §7）。
let panic = lmb (let msg) {
  __emit("panic", msg);
  io.exit(2)
};

export set_debug, debugging, debug, error, error_at, usage_error,
       not_implemented, panic;
