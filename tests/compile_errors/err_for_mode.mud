;; 编译错误：for 变量必须带 let/var（v3.7）。
let main = lmb () {
  for v in [1, 2] { 0 }
};

export main;