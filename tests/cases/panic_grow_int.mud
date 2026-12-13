;; 运行期 panic：grow 的第二个实参不是 int（01 §9.5 的 grow 文案）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.grow([], "x"))
};

export main;