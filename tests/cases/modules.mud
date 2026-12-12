;; modules.mud — 模块的值是记录；跨模块取字段再调用。
let std = import("prelude");
let say = std.say;
let format = std.format;
let pair = import("pair");
let make = pair.make;              ;; 一行别名，就是取字段

let main = lmb () {
  let p = make(1, 2);
  say(format("{} {}", [pair.first(p), pair.second(p)]));
  let q = pair.swap(p);
  say(format("{} {}", [q.first, q.second]))
};

export main;