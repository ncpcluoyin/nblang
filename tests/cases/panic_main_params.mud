;; 运行期 panic：入口以 0 个实参调用，main 需要实参（08 §2.1）。
;; 静态看不出一个值的元数，所以这不是编译错误。
let main = lmb (let x) {
  x
};

export main;