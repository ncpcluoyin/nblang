;; math.mud — 外部 C 库绑定（std/c/math）：float 角色 ↔ C double。
let std = import("prelude");
let math = import("std/c/math");
let say = std.say;
let format = std.format;

let main = lmb () {
  say(format("{} {}", [math.sqrt(9.0), math.pow(2.0, 10.0)]));
  say(format("{} {}", [math.floor(3.9), math.ceil(3.1)]));
  say(format("{} {}", [math.fabs(-2.5), math.fabs(2.5)]))
};

export main;