;; math_demo.mud — 浮点与 C 库绑定。
let io = import("std/core/io");
let string = import("std/core/string");
let math = import("std/c/math");
let say = io.say;
let format = string.format;

let main = lmb () {
  say(format("sqrt(2) = {}", [math.sqrt(2.0)]));
  say(format("pow(2, 10) = {}", [math.pow(2.0, 10.0)]));
  say(format("floor(3.9) = {}", [math.floor(3.9)]));
  say(format("ceil(3.1) = {}", [math.ceil(3.1)]));
  say(format("fabs(-2.5) = {}", [math.fabs(-2.5)]))
};

export main;