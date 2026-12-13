;; logic.mud — and/or/not/in/not in/is 的语义细节。
let std = import("prelude");
let say = std.say;
let format = std.format;

let main = lmb () {
  let xs = [1, 2];
  say(format("{} {}", [2 in xs, 2 not in xs]));
  ;; not 比比较低：not 2 in xs 读作 not (2 in xs)
  say(format("{} {}", [not 2 in xs, not (2 in xs)]));
  ;; not 的优先级在比较之下：not 1 == 2 读作 not (1 == 2)，得 1（00 §2，v3.32）
  say(format("{} {}", [not 1 == 2, not (1 == 2)]));
  ;; and / or 的结果归一成 0/1，且真短路：右边只有被求值才会除零 panic
  say(format("{} {} {}", [1 and 2, 0 or 2, 0 and 2]));
  say(format("{} {}", [0 and (1 / 0), 1 or (1 / 0)]));
  ;; is 只收引用类型；null 是单例
  say(format("{} {} {}", [xs is xs, xs is not [1, 2], null is null]));
  ;; 混搭类型用 == 返回 0，不 panic（01 §6）
  say(format("{} {}", [1 == "1", null == 1]))
};

export main;
