;; vec.mud — std/core/vec：可增长数组库（record 包定长数组 + 手写扩容）。
let std = import("prelude");
let vec = import("std/core/vec");
let say = std.say;
let format = std.format;

let main = lmb () {
  let v = vec.new();
  say(vec.len(v));
  vec.push(v, 10);
  vec.push(v, 20);
  vec.push(v, 30);
  say(format("{} {}", [vec.len(v), vec.get(v, 1)]));
  vec.set(v, 0, 99);
  say(format("{} {} {}", [vec.get(v, 0), vec.get(v, 1), vec.get(v, 2)]));
  ;; 扩容路径：超过初始容量
  var i = 0;
  while i < 20 {
    vec.push(v, i);
    i = i + 1
  };
  say(format("{} {}", [vec.len(v), vec.get(v, 22)]))
};

export main;