;; arrays.mud — 定长数组：字面量、下标、写入、filled、slice、迭代、in。
;; 注意 v3.13 的 join 只收 str 元素（02 §3.3），所以这里用 format 逐个打印。
let std = import("prelude");
let say = std.say;
let format = std.format;
let len = std.len;
let filled = std.filled;
let slice = std.slice;

let main = lmb () {
  let a = [1, 2, 3];
  say(format("{} {}", [len(a), a[1]]));
  a[1] = 20;
  say(format("{} {} {}", [a[0], a[1], a[2]]));
  let sevens = filled(3, 7);
  say(format("{} {} {}", [sevens[0], sevens[1], sevens[2]]));
  let tail = slice(a, 1, 3);
  say(format("{} {}", [tail[0], tail[1]]));
  ;; for 逐元素；break / continue 生效
  var total = 0;
  for let v in a {
    if v == 2 { continue };
    total = total + v
  };
  say(total);
  say(format("{} {}", [20 in a, 5 in a]));
  ;; 空数组
  let empty = [];
  say(len(empty))
};

export main;