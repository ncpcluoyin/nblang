;; to_string.mud — type_of 分派后的回归（02 §3.3 / §3.3.1 v3.35）：
;; int 的边界（INT64_MIN 是 scratch 的最长输出）、float 的 %.17g、str/null 直通。
let std = import("prelude");
let say = std.say;
let format = std.format;
let to_string = std.to_string;
let parse_int = std.parse_int;
let len = std.len;

let main = lmb () {
  say(format("{} {}", [to_string(0), to_string(-1)]));
  ;; INT64_MIN：十进制 20 个字节（含负号），scratch 的最坏情况
  let min = -9223372036854775807 - 1;
  say(to_string(min));
  say(to_string(9223372036854775807));
  say(format("len={}", [len(to_string(min))]));
  ;; 纯 %.17g，不补 .0（补 .0 是 -ast 的规则，不是 to_string 的）
  say(format("[{}] [{}]", [to_string(1.0), to_string(0.5)]));
  say(format("[{}] [{}]", [to_string("a"), to_string(null)]));
  ;; 十进制往返：parse_int(to_string(x)) == x
  let big = 9223372036854775807;
  say(format("{} {}", [parse_int(to_string(big)) == big,
                       parse_int(to_string(min)) == min]))
};

export main;