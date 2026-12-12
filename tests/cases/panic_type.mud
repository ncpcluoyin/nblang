;; 运行期 panic：算术遇到非数值。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(1 + "a")
};

export main;