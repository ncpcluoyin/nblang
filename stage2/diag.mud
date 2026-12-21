;; stage1/diag.mud — 诊断消息与退出：stage1 版的 messages.py（spec/04-interfaces.md §6、§7）
;;
;; 为什么单独一个模块：词法、语法、模块扫描都会报错，但谁都不该直接写
;; stderr，也不该自己决定退出码。出口只留在这里，S1 之后才不用回头改各模块。
;;
;; 契约（与 stage0 对齐，见 04 §7、00 §9）：
;;   * 用户源码有问题      -> error() / error_at()：写 "<位置>error: ..."，
;;                            退 1；
;;   * 命令行用错（04 §8） -> usage_error()：写 "nblc: error: ..."，退 2；
;;   * 功能尚未实现        -> not_implemented()：写 "nblc: error: <what> is not
;;                            implemented yet"，退 2（stage0 对 -S 就是这样）；
;;   * 编译器自身 bug      -> panic()：写 "nblc: panic: ..."，退 2；不打印汇总；
;;   * -V 调试信息         -> set_debug() / debug()，写 stderr，不影响 stdout
;;                            快照（tests/run.py 只比对 stdout）。
;;
;; ── 汇总行（00 §9 的最后一条）──────────────────────────────────────────
;; stage0 的退出前汇总：error/warning 计数非零时追加一行
;;     nblc: 2 errors, 1 warning
;; 它不只影响"人看着舒服"：编译错误用例比对的是 stderr 原文，少这一行就是
;; 字节不一致。所以这里也记计数，并在 finish() 里补上。
;;
;; 与 stage0 的差别：stage0 累积错误、最后统一退出；语言层没有异常，默认
;; 走 fail-fast —— error() / error_at() 报完第一条就退。**但有些阶段的错误
;; 是成批报的**（扫描期的 export 校验会一次报好几条），所以另外留了
;; report() / report_at()：只记账 + 打印、不退出，调用方报完后自己调
;; finish(1)。两者共用同一套计数，汇总行因此仍然正确。
;;
;; TODO：stage0 在 stderr 是终端时给级别上色（messages.py 的 paint），S1 收尾
;;       时再补；快照测试都重定向，颜色不影响比对。

let io     = import("std/core/io");
let string = import("std/core/string");
let vec    = import("std/core/vec");

;; 消息前缀里的程序名，固定 "nblc"（04 §8：stage1 的可执行文件也叫这个名字）。
let PROG<str> = "nblc";

;; 模块级状态：-V 开关与 error/warning 计数。03 §7 要求模块级 var 只做
;; 初始化时的绑定与计数，不产生用户可见的副作用。
var __debug<int> = 0;
var __errors<int> = 0;
var __warnings<int> = 0;

let set_debug = lmb (let flag<int>)<null> {
  __debug = flag
};

let debugging = lmb ()<int> {
  __debug
};

;; 写一行 "nblc: <level>: <msg>"。消息一律走 stderr，从不进 stdout。
let __emit = lmb (let level<str>, let msg<str>)<null> {
  io.write(io.stderr, PROG);
  io.write(io.stderr, ": ");
  io.write(io.stderr, level);
  io.write(io.stderr, ": ");
  io.write(io.stderr, msg);
  io.write(io.stderr, "\n")
};

;; 带位置的一行："<file>:<line>:<col>: <level>: <msg>"（00 §9、04 §6）。
;; file 是**模块名**（04 §1），不是磁盘路径。
let __emit_at = lmb (let file<str>, let line<int>, let col<int>, let level<str>, let msg<str>)<null> {
  io.write(io.stderr,
           string.format("{}:{}:{}: {}: {}\n",
                         [file, line, col, level, msg]))
};

;; "1 error" / "2 errors"（与 stage0 util.plural 相同）。
let __plural = lmb (let count<int>, let word<str>)<str> {
  if count == 1 {
    string.format("{} {}", [count, word])
  } else {
    string.format("{} {}s", [count, word])
  }
};

;; 退出前的汇总行（00 §9）。没有 error/warning 时什么都不打印。
let summary = lmb ()<null> {
  if __errors == 0 and __warnings == 0 { return null };
  let parts = vec.new();
  if __errors > 0 { vec.push(parts, __plural(__errors, "error")) };
  if __warnings > 0 { vec.push(parts, __plural(__warnings, "warning")) };
  io.write(io.stderr,
           string.format("{}: {}\n",
                         [PROG, string.join(vec.to_array(parts), ", ")]))
};

;; 报完一批消息后收尾：打印汇总行，按给定码退出。
let finish = lmb (let code<int>)<null> {
  summary();
  io.exit(code)
};

;; -V 调试信息；没开就什么都不做。
let debug = lmb (let msg<str>)<null> {
  if __debug == 1 { __emit("debug", msg) }
};

;; 只记账并打印，不退出。给"一次报多条"的阶段用（扫描期的 export 校验）。
let report = lmb (let msg<str>)<null> {
  __errors = __errors + 1;
  __emit("error", msg)
};

let report_at = lmb (let file<str>, let line<int>, let col<int>, let msg<str>)<null> {
  __errors = __errors + 1;
  __emit_at(file, line, col, "error", msg)
};

;; 用户源码错误（没有位置信息）：报完立即退 1。
let error = lmb (let msg<str>)<null> {
  report(msg);
  finish(1)
};

;; 带位置的用户源码错误：`<file>:<line>:<col>: error: <msg>`（04 §6）。
let error_at = lmb (let file<str>, let line<int>, let col<int>, let msg<str>)<null> {
  report_at(file, line, col, msg);
  finish(1)
};

;; 命令行用法错误（04 §8：退出码 2）。
let usage_error = lmb (let msg<str>)<null> {
  report(msg);
  finish(2)
};

;; 尚未实现的功能：S1 骨架里各阶段用它占位。
;; 文本与 stage0 的 `-S is not implemented yet` 一致（报完打汇总、退 2）。
let not_implemented = lmb (let what<str>)<null> {
  report(string.format("{} is not implemented yet", [what]));
  finish(2)
};

;; 编译器自身不变量被打破（04 §7）：panic 是 assert，不打印汇总。
let panic = lmb (let msg<str>)<null> {
  __emit("panic", msg);
  io.exit(2)
};

;; 编译器自身不完整（例如找不到 runtime/nbrt.h）：退 2，不打印汇总。
;; 与 panic 的区别只在文本：stage0 的 runtime_h.py 用 "internal error"，
;; 它更准确地说明"环境缺文件"而不是"代码里有 bug"。
let internal_error = lmb (let msg<str>)<null> {
  io.write(io.stderr, string.format("{}: internal error: {}\n", [PROG, msg]));
  io.exit(2)
};

;; 警告：记账并打印，不退出（例如 -o 不以 .c 结尾时的提示）。
let warning = lmb (let msg<str>)<null> {
  __warnings = __warnings + 1;
  __emit("warning", msg)
};

;; 带位置的警告：`<file>:<line>:<col>: warning: <msg>`（00 §9）。
;; 目前唯一的来源是 parser：`_` 之后的 match 分支不可达（01 §4.3 不报错，
;; 只给 warning）。stage0 的 messages.warning(msg, loc) 就是这个形状。
let warning_at = lmb (let file<str>, let line<int>, let col<int>, let msg<str>)<null> {
  __warnings = __warnings + 1;
  io.write(io.stderr,
           string.format("{}:{}:{}: warning: {}\n", [file, line, col, msg]))
};

;; note：只打印，不计数（stage0 的 messages.note 同样不计数）。
let note = lmb (let msg<str>)<null> {
  __emit("note", msg)
};

export set_debug, debugging, debug, error, error_at, report, report_at,
       usage_error, not_implemented, panic, internal_error,
       warning, warning_at, note,
       summary, finish;