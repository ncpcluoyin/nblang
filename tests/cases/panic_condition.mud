;; 运行期 panic：条件必须是 int。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  if "x" { say(1) }
};

export main;