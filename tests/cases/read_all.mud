;; read_all.mud — 读到 EOF 的全部字节。
let std = import("prelude");
let say = std.say;
let format = std.format;
let read_all = std.read_all;
let len = std.len;
let stdin = std.stdin;

let main = lmb () {
  let text = read_all(stdin);
  say(len(text));
  say(text)
};

export main;