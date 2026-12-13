;; 编译错误：浮点字面量超出 binary64 范围（01 §7.2，v3.32）。
;; 计算产生的 ±∞ / NaN 不受影响，只有字面量越界是错误。
let x = 1.0e999;

let main = lmb () {
  x
};

export main;