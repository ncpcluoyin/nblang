;; 编译错误：match 模式不能是裸名字（v3.7 删除了 SYMBOL 模式）。
let main = lmb () {
  match 1 {
    n -> n,
  }
};

export main;