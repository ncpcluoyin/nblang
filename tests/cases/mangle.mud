;; mangle.mud — 模块名 → C 标识符必须单射（09 §3，v3.30）。
;; "a/b" 与 "a__b" 若撞成同一个 nb_mod_*，链接期会报重复符号。
let std = import("prelude");
let say = std.say;
let format = std.format;
let slash = import("a/b");
let underscore = import("a__b");

let main = lmb () {
  say(format("{} {}", [slash.v, underscore.v]))
};

export main;