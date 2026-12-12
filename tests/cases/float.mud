;; float.mud — fp64：字面量、混合提升、比较、NaN、转换。
let std = import("prelude");
let say = std.say;
let format = std.format;
let to_float = std.to_float;
let to_int = std.to_int;
let parse_float = std.parse_float;
let to_string = std.to_string;

let main = lmb () {
  ;; 隐式提升只发生在 + - * /
  say(format("{} {} {}", [1.5 + 2, 2 * 0.5, 3.0 / 2.0]));
  ;; 浮点按 IEEE，不 panic
  say(format("{} {}", [0.0 / 0.0 == 0.0 / 0.0, 0.0 / 0.0 != 0.0 / 0.0]));
  say(format("{} {}", [0.0 / 0.0 < 1.0, 1.0 / 0.0 > 1.0e300]));
  ;; 数值之间允许提升比较
  say(format("{} {}", [1 < 1.5, 2.0 == 2]));
  ;; 转换
  say(format("{} {} {}", [to_float(7), to_int(3.9), to_int(-3.9)]));
  say(format("{} {}", [parse_float(" 2.5 "), parse_float("-0.25")]));
  ;; float 的 to_string 固定 %.17g
  say(to_string(0.1));
  say(to_string(3.5));
  say(to_string(1.0));
  ;; match 先比类型再比值：2 不匹配 2.0，NaN 永不匹配
  say(match 2.0 { 2 -> "int", 2.0 -> "float", _ -> "other" });
  say(match 0.0 / 0.0 { 0.0 -> "nan matched", _ -> "nan unmatched" })
};

export main;