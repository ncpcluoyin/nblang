;; 编译错误：import 只能出现在顶层 let，不能是 var。
var m = import("prelude");

let main = lmb () {
  0
};

export main;