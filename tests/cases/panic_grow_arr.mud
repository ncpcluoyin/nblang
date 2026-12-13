;; 运行期 panic：grow 的第一个实参不是数组（01 §9.5 的 grow 文案）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.grow("x", 2))
};

export main;