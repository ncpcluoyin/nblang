;; 编译错误：赋值目标的链必须以名字开头，不能是调用的结果（00 §3 lvalue）。
let f = lmb () { record[ x: 1 ] };

let main = lmb () {
  f().x = 2
};

export main;