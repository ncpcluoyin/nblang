;; time.mud — std/c/time：clock / difftime / CLOCKS_PER_SEC。
;;
;; 时钟值本身不确定，所以这里只断言性质：常量 > 0、clock 不回退、
;; difftime 的差可精确表示。真正的"时间流逝"断言在测试里不可靠。
let std = import("prelude");
let time = import("std/c/time");
let say = std.say;
let format = std.format;

let main = lmb () {
  if time.clocks_per_sec <= 0 {
    std.panic("CLOCKS_PER_SEC must be positive")
  };

  let t0 = time.clock();
  var i = 0;
  while i < 1000 { i = i + 1 };
  let t1 = time.clock();
  if t1 < t0 {
    std.panic("clock went backwards")
  };

  ;; difftime(time_t, time_t) -> double：两个实参都是整数（07 §2 的 int 角色）。
  say(format("difftime: {}", [time.difftime(10, 4)]));
  say("time ok")
};

export main;