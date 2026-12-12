;; tests/ir/basic.mud — 降级文本的基础形状（调用、绑定、闭包、导出）。
let io = import("std/core/io");

let add = lmb (let a, let b) {
  a + b
};

let main = lmb () {
  io.say(add(1, 2))
};

export add, main;