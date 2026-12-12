;; 运行期 panic：语言层 panic(str)，消息带当前语句的源码位置。
let std = import("prelude");
let say = std.say;
let panic = std.panic;

let main = lmb () {
  panic("boom")
};

export main;