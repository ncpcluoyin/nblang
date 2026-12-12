;; 编译错误：绑定语句缺分号（在函数体里，避开扫描期对顶层形状的依赖）。
let main = lmb () {
  let y = 1
  y
};

export main;