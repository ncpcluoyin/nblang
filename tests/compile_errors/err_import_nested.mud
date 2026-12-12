;; 编译错误：import 只能在顶层 let 右侧。
let main = lmb () {
  let std = import("prelude");
  std
};

export main;