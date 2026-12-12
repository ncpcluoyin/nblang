;; 运行期 panic：immutable —— 给 let 绑的名字赋值。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  let x = 1;
  x = 2;
  say(x)
};

export main;