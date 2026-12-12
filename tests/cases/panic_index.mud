;; 运行期 panic：下标越界。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say([1, 2][5])
};

export main;