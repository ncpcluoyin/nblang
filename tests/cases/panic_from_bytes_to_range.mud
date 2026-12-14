;; 运行期 panic：from_bytes 的 to 超过数组长度（01 §9.5 / 02 §3.3 v3.35）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.from_bytes([65, 66], 0, 3))
};

export main;