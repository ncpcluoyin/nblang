;; hello.mud — 最小程序：模块记录 + main 入口 + say 是普通 nblang 函数。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say("hello, nblang")
};

export main;