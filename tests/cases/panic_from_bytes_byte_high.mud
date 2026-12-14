;; 运行期 panic：from_bytes 的元素超出 255。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.from_bytes([256], 0, 1))
};

export main;