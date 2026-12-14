;; 运行期 panic：from_bytes 的第一个实参不是 arr（消息用语言层名字，01 §9.5）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.from_bytes("abc", 0, 1))
};

export main;