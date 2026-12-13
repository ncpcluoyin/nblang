;; 编译错误：十六进制字面量与十进制同一个值域（01 §7.1）。
;; 语言没有无符号类型，0xFFFFFFFFFFFFFFFF 不是"全 1 位模式"，是越界。
let x = 0xFFFFFFFFFFFFFFFF;

let main = lmb () {
  x
};

export main;