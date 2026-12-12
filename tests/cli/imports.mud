;; CLI 快照用例：import / export / 绑定形式（v3.13 的 std 按模块 import）。
let io = import("std/core/io");
let say = io.say;
let main = lmb () {
  say("x")
};
export main;