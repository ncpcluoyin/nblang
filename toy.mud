;; toy.mud — nblang stage0 的玩具程序（规范 v3.27）
;;
;; 一个文件里放三个小把戏，顺便把语言的常用能力过一遍：
;;   1. 汉诺塔（递归 + 字符串参数）
;;   2. 素数筛（定长数组 filled / set_at / at / slice）
;;   3. 帕斯卡三角（定长数组逐行构造 + record 返回值）
;;
;; 运行：
;;   python build.py toy.mud --run

let io = import("std/core/io");
let string = import("std/core/string");
let array = import("std/core/array");

let say = io.say;
let format = string.format;
let len = array.len;
let at = array.at;
let set_at = array.set_at;
let filled = array.filled;
let slice = array.slice;
let join = string.join;

;; 顶部/底部用的分隔线
let bar = "  +----------------------------------------------+";

;; join 只收 str 元素（02 §3.3）：把整数数组逐项 to_string 后再 join。
let join_ints = lmb (let xs, let sep) {
  let n = len(xs);
  let texts = filled(n, "");
  var i = 0;
  while i < n {
    set_at(texts, i, string.to_string(at(xs, i)));
    i = i + 1
  };
  join(texts, sep)
};

;; 汉诺塔：把 n 个盘子从 from 经 via 挪到 to，返回移动次数。
let hanoi = lmb (let n, let from, let to, let via) {
  if n == 0 { return 0 };
  let left = hanoi(n - 1, from, via, to);
  say(format("  move disk {} : {} -> {}", [n, from, to]));
  let right = hanoi(n - 1, via, to, from);
  left + right + 1
};

;; 素数筛：下标就是数，1 表示还在候选里；返回素数表与个数。
let sieve = lmb (let limit) {
  let marks = filled(limit + 1, 1);
  set_at(marks, 0, 0);
  set_at(marks, 1, 0);

  var p = 2;
  while p * p <= limit {
    if at(marks, p) == 1 {
      var m = p * p;
      while m <= limit {
        set_at(marks, m, 0);
        m = m + p
      }
    };
    p = p + 1
  };

  ;; 收集：定长数组是原语，可增长不是，所以先开够再数。
  let primes = filled(limit + 1, 0);
  var count = 0;
  var i = 0;
  while i <= limit {
    if at(marks, i) == 1 {
      set_at(primes, count, i);
      count = count + 1
    };
    i = i + 1
  };
  record[ list: slice(primes, 0, count), count: count ]
};

;; 帕斯卡三角：两端为 1，中间由上一行两两相加。
let pascal = lmb (let rows) {
  var row = [1];
  var r = 0;
  while r < rows {
    say(format("  {}", [join_ints(row, " ")]));
    let next = filled(len(row) + 1, 1);
    var k = 1;
    while k < len(row) {
      set_at(next, k, at(row, k - 1) + at(row, k));
      k = k + 1
    };
    row = next;
    r = r + 1
  }
};

let main = lmb () {
  say(bar);
  say("  |            nblang toy box (v3.27)           |");
  say(bar);

  ;; ---------------------------------------------------------------- 1
  say("");
  say("[1] 汉诺塔 4 层");
  let moves = hanoi(4, "A", "C", "B");
  say(format("  total moves: {}", [moves]));

  ;; ---------------------------------------------------------------- 2
  say("");
  let limit = 50;
  let found = sieve(limit);
  say(format("[2] 不超过 {} 的素数（共 {} 个）", [limit, found.count]));
  say(format("  {}", [join_ints(found.list, " ")]));

  ;; ---------------------------------------------------------------- 3
  say("");
  say("[3] 帕斯卡三角 8 行");
  pascal(8);

  ;; ----------------------------------------------------------------
  say("");
  say(bar);
  say("  玩具结束：stage0 产 C，cc 编译运行。")
};

export main;