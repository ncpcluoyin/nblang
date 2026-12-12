;; hello.mud — 最小可运行程序（v3.13 的 std 按模块 import）。
;; 入口不是文件名，而是"可达模块里唯一导出 main 的那个"（01 §1）。
let io = import("std/core/io");
let say = io.say;                  ;; 一行别名，之后当普通函数用

let main = lmb () {
  say("hello, nblang")
};

export main;