;; read_byte.mud — 逐字节读 stdin；EOF 给 null。
let std = import("prelude");
let say = std.say;
let format = std.format;
let read_byte = std.read_byte;
let stdin = std.stdin;

let main = lmb () {
  say(read_byte(stdin));
  say(read_byte(stdin));
  say(read_byte(stdin));
  say(read_byte(stdin) is null)
};

export main;