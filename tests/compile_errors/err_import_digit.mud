;; 编译错误：模块名每个段的首字符必须是字母或 '_'（08 §1，v3.30）。
;; 否则模块名会变成 nb_mod_123 这种编不过的 C 标识符。
let bad = import("123");

let main = lmb () {
  bad
};

export main;