;; 编译错误：lmb 参数必须带 let/var（v3.7）。
let f = lmb (x) { x };

let main = lmb () {
  f(1)
};

export main;