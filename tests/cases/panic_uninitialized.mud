;; 运行期 panic：uninitialized —— 槽位已建立、右侧还没求值完就读。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  let x = x;
  say(x)
};

export main;