;; 运行期 panic：% 只收 int，float 出现即错。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(1.5 % 2)
};

export main;