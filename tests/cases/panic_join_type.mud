;; 运行期 panic：join 的分隔符类型错。消息用语言层名字（01 §9.5）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.join(["a"], 2))
};

export main;