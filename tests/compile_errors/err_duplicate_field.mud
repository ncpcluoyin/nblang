;; 编译错误：记录字面量字段重复。
let r = record[ x: 1, x: 2 ];

let main = lmb () {
  r
};

export main;