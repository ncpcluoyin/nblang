;; 编译错误：名字没声明（v3.13 起 unbound 是编译错误，不是运行期 panic）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(nope)
};

export main;