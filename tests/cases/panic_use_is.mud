;; 运行期 panic：对引用类型用 ==（应该用 is）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say([1] == [1])
};

export main;