;; guess.mud — 猜数字（交互式，v3.13 可以逐行读 stdin 了）。
;;
;; 运行：
;;   python build.py examples/guess.mud --run              ;; 种子 1
;;   python build.py examples/guess.mud --run -- 12345     ;; 指定种子
;;
;; 答案 = rand() % 100 + 1；srand 的种子来自第一个命令行参数（缺省 1），
;; 所以同一 seed 的答案序列固定，便于测试与演示。

let io = import("std/core/io");
let string = import("std/core/string");
let array = import("std/core/array");
let mem = import("std/c/stdlib");

let say = io.say;
let write = io.write;
let read_line = io.read_line;
let parse_int = string.parse_int;
let format = string.format;
let len = array.len;
let at = array.at;
let stdin = io.stdin;

;; 只接受可选负号 + 十进制数字；空串、非数字都算非法输入。
let is_number = lmb (let text) {
  let n = len(text);
  if n == 0 { return 0 };
  var i = 0;
  if at(text, 0) == 45 { i = 1 };       ;; '-'
  if i == n { return 0 };
  var ok = 1;
  while i < n {
    let code = at(text, i);
    if code < 48 or code > 57 { ok = 0 };
    i = i + 1
  };
  ok
};

;; 读一行：EOF 给 null。非法输入交给调用方处理（返回原行，由 main 判）。
let read_line_or_null = lmb () {
  read_line(stdin)
};

let main = lmb () {
  ;; 种子：第一个参数，缺省 1。
  let args = io.arguments();
  var seed = 1;
  if len(args) > 0 {
    if is_number(args[0]) == 1 { seed = parse_int(args[0]) }
  };
  mem.srand(seed);
  let secret = (mem.rand() % 100) + 1;
  var tries = 0;

  say("我想好了一个 1..100 的整数，来猜猜看（直接回车退出）");
  var playing = 1;
  while playing == 1 {
    write(io.stdout, "> ");
    let line = read_line_or_null();
    if line == null {
      say("再见");
      playing = 0
    } else if is_number(line) == 0 {
      say("请输入一个整数")
    } else {
      let guess = parse_int(line);
      tries = tries + 1;
      if guess < secret {
        say("太小了")
      } else if guess > secret {
        say("太大了")
      } else {
        say(format("猜对了！用了 {} 次", [tries]));
        playing = 0
      }
    }
  }
};

export main;