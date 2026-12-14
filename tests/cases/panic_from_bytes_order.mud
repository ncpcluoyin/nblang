;; 运行期 panic：from_bytes 的 to < from（空区间之外的反向区间）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.from_bytes([65, 66], 2, 1))
};

export main;