;; 运行期 panic：format 的占位符数量必须与实参数相等。
let std = import("prelude");
let say = std.say;
let format = std.format;

let main = lmb () {
  say(format("{} {}", [1]))
};

export main;