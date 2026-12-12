;; 编译错误：循环依赖 cycle_a -> cycle_b -> cycle_a。
let a = import("cycle_a");

let main = lmb () {
  0
};

export main;