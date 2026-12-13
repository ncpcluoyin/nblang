;; 运行期 panic：at 的操作数类型错，期望类型的写法取自 02 §3 的角色列。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.at(3, 0))
};

export main;