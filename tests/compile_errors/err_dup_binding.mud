;; 编译错误：同一作用域重复绑定。
let x = 1;
let x = 2;

let main = lmb () {
  x
};

export main;