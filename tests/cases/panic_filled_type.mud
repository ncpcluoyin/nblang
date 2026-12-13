;; 运行期 panic：filled 的参数类型错。消息用语言层名字（01 §9.5）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.filled("x", null))
};

export main;