;; read_line.mud — 逐行读 stdin：不含换行，空行给 ""，EOF 给 null。
let std = import("prelude");
let say = std.say;
let read_line = std.read_line;
let stdin = std.stdin;

let main = lmb () {
  let first = read_line(stdin);
  say(first);
  let second = read_line(stdin);
  say(second);
  let third = read_line(stdin);
  say(third);
  let after = read_line(stdin);
  say(after is null)
};

export main;