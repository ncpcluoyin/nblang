;; 运行期 panic：float 不能作条件。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  if 1.5 { say(1) }
};

export main;