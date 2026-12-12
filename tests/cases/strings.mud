;; strings.mud — 不可变字节串：长度、下标、切片、查找、切分、格式化、转换。
let std = import("prelude");
let say = std.say;
let format = std.format;
let len = std.len;
let at = std.at;
let slice = std.slice;
let join = std.join;
let find = std.find;
let split = std.split;
let char_code = std.char_code;
let character = std.character;
let parse_int = std.parse_int;
let to_string = std.to_string;

let main = lmb () {
  let text = "hello";
  say(format("{} {}", [len(text), at(text, 1)]));
  ;; 中文一个字三个字节：长度按字节算
  say(format("{} {}", [len("中文"), at("中文", 0)]));
  say(slice(text, 1, 3));
  say(join(["a", "b", "c"], "-"));
  say(join(split("a,b,,c", ","), "|"));
  say(format("{} {} {}", [find("hello", "ll", 0), find("hello", "z", 0), find("hello", "l", 3)]));
  say(format("{} {}", [char_code("A"), character(66)]));
  say(format("{} {}", [parse_int(" -42 "), to_string(123)]));
  ;; 花括号转义
  say(format("{{x}} {}", ["y"]));
  ;; 字符串可迭代，逐字节给 int
  for let ch in "AB" { say(ch) }
};

export main;