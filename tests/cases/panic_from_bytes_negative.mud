;; 运行期 panic：from_bytes 的 from 为负。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.from_bytes([65], -1, 1))
};

export main;