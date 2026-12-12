;; 编译错误：函数参数重复。
let f = lmb (let x, let x) { x };

let main = lmb () {
  0
};

export main;