;; tests/ir/control.mud — 控制流/数据构造/match 的降级文本。
let io = import("std/core/io");

let describe = lmb (let v) {
  match v {
    0 -> "zero",
    null -> "null",
    _ -> "other",
  }
};

let main = lmb () {
  var i = 0;
  while i < 3 { i = i + 1 };
  for let v in [1, 2, 3] {
    if v == 2 { continue };
    i = i + v
  };
  let p = record[ x: 1, y: 2 ];
  p.x = p.x + 1;
  io.say(describe(p.x))
};

export main;