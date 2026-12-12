;; 运行期 panic：NaN 不能转 int。
let std = import("prelude");
let say = std.say;
let to_int = std.to_int;

let main = lmb () {
  say(to_int(0.0 / 0.0))
};

export main;