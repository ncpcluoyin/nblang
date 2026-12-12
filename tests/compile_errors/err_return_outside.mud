;; 编译错误：return 不在函数里（main 存在，保证能走到解析期）。
return 1;

let main = lmb () {
  0
};

export main;