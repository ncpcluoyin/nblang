;; 编译错误：main 必须是 0 参数函数。
let main = lmb (let x) {
  x
};

export main;