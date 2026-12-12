;; 运行期 panic：arity —— 实参数与形参数不符。
let std = import("prelude");
let say = std.say;

let one = lmb (let a) { a };

let main = lmb () {
  say(one())
};

export main;