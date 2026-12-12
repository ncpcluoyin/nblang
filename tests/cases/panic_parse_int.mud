;; 运行期 panic：parse_int 遇到非数字。
let std = import("prelude");
let say = std.say;
let parse_int = std.parse_int;

let main = lmb () {
  say(parse_int("abc"))
};

export main;