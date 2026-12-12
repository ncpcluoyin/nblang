;; 运行期 panic：parse_float 必须整串消费。
let std = import("prelude");
let say = std.say;
let parse_float = std.parse_float;

let main = lmb () {
  say(parse_float("1.5x"))
};

export main;