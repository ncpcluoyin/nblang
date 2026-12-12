;; 编译错误：c_bind_* 只能出现在顶层 let/var 的整个右侧（07 §1）。
let main = lmb () {
  let f = c_bind_func("nb_len", [value], value);
  f
};

export main;