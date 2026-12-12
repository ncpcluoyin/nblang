;; CLI 快照用例：import / export / 绑定形式（std 按模块 import，08 §1）。
let io = import("std/core/io");
let say = io.say;
let main = lmb () {
  say("x")
};
export main;