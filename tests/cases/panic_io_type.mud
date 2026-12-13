;; 运行期 panic：io.close 的参数类型错。消息用语言层名字（01 §9.5）。
let std = import("prelude");
let io = import("std/core/io");
let say = std.say;

let main = lmb () {
  say(io.close("x"))
};

export main;