;; 运行期 panic：对值类型用 is（应该用 ==）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(1 is 1)
};

export main;