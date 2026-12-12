;; 运行期 panic：整数除零。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(1 / 0)
};

export main;