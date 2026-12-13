;; array_grow.mud — array.grow：纯函数，返回更长的数组，前 len(a) 个照抄。
let std = import("prelude");
let say = std.say;
let format = std.format;

let main = lmb () {
  let a = [1, 2];
  let b = std.grow(a, 4);
  say(format("{} {}", [std.len(a), std.len(b)]));
  say(format("{} {} {} {}", [std.at(b, 0), std.at(b, 1), std.at(b, 2) is null,
                             std.at(b, 3) is null]));
  say(format("{}", [std.len(std.grow([], 3))]))
};

export main;