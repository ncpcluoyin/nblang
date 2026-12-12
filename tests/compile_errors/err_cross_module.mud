;; 编译错误：跨模块字段必须是对方 export 过的名字。
let pair = import("pair");

let main = lmb () {
  pair.nope(1, 2)
};

export main;