;; ctype.mud — C 分类函数返回 0/非 0，语言侧用 `!= 0` 归一成 0/1。
let std = import("prelude");
let ctype = import("std/c/ctype");
let say = std.say;
let format = std.format;

let main = lmb () {
  say(format("{} {}", [ctype.toupper(97), ctype.tolower(65)]));
  say(format("{} {} {}", [ctype.isdigit(48) != 0, ctype.isalpha(65) != 0,
                          ctype.isalpha(49) != 0]));
  say(format("{} {}", [ctype.isspace(32) != 0, ctype.isalnum(95) != 0]))
};

export main;