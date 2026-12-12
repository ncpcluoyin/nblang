;; const.mud — c_bind_value：常量绑定，以及"每次读都重新取值"的形态。
let std = import("prelude");
let stdio = import("std/c/stdio");
let say = std.say;
let format = std.format;

let main = lmb () {
  say(format("{} {} {}", [stdio.seek_set, stdio.seek_cur, stdio.seek_end]));
  ;; 顶层 let 把动态绑定读成普通值，也是一次读取
  let end = stdio.seek_end;
  say(end)
};

export main;