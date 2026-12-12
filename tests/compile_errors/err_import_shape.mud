;; 编译错误：import 必须是顶层 let 的整个右侧，不能藏在数组里。
let xs = [import("prelude")];

let main = lmb () {
  0
};

export main;