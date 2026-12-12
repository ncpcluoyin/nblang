;; 编译错误：export 的名字不是本模块顶层绑定。
let x = 1;

let main = lmb () {
  x
};

export main, y;