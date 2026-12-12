;; 编译错误：整数字面量越界。
let x = 9223372036854775808;

let main = lmb () {
  x
};

export main;