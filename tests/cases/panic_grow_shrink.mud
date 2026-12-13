;; 运行期 panic：array.grow 不能缩短。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.len(std.grow([1, 2, 3], 2)))
};

export main;