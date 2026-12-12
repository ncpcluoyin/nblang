;; read_eof.mud — 没有输入时：read_line 给 null，read_all 给 ""。
let std = import("prelude");
let say = std.say;
let format = std.format;
let read_line = std.read_line;
let read_all = std.read_all;
let len = std.len;
let type_of = std.type_of;
let stdin = std.stdin;

let main = lmb () {
  say(read_line(stdin) is null);
  let rest = read_all(stdin);
  say(format("{} {}", [type_of(rest), len(rest)]))
};

export main;