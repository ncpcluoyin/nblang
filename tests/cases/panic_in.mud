;; 运行期 panic：in 的右侧必须是 arr。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(1 in "abc")
};

export main;