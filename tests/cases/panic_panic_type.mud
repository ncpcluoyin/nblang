;; 运行期 panic：panic 自己的参数类型错。消息用语言层名字（01 §9.5）。
let std = import("prelude");

let main = lmb () {
  std.panic(3)
};

export main;