;; 运行期 panic：len 的操作数类型错（01 §9.5 的通用格式）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.len(lmb () { 1 }))
};

export main;