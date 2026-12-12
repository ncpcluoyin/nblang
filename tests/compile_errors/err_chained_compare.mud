;; 编译错误：没有链式比较。
let main = lmb () {
  if 1 < 2 < 3 { 1 }
};

export main;