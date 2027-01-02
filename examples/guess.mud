;; guess.mud — 猜数字（项目根目录版）
;;
;; 运行：
;;   python build.py guess.mud --run
;;   python build.py guess.mud --run -- 12345     ;; 指定随机种子
;;
;; 说明（规范 v3.28）：
;;   * 输入用 std/core/io 的 read_line(io.stdin)：逐行读，EOF 给 null；
;;   * 随机数来自 std/c/stdlib 的 rand/srand（C 库绑定，rand 返回 int）；
;;   * 空行视为退出；非法输入会重新提示，不会 panic；
;;   * 语言没有 try/catch，所以"输入不合法"必须先自己判定再 parse_int。

let io = import("std/core/io");
let string = import("std/core/string");
let array = import("std/core/array");
let mem = import("std/c/stdlib");
let ctype = import("std/c/ctype");

let say = io.say;
let write = io.write;
let read_line = io.read_line;
let parse_int = string.parse_int;
let format = string.format;
let len = array.len;      ;; len 同时接受 str 与 arr
let at = array.at;        ;; at 对 str 返回 0..255 的字节

;;这里引入time时间戳来作为seed
let _time = import("std/c/time");
let time = _time.time;

;; 是否为一个合法的十进制整数（允许一个前导负号）。
let is_number = lmb (let text) {
  let n = len(text);
  if n == 0 { return 0 };
  var i = 0;
  if at(text, 0) == 45 { i = 1 };          ;; '-'
  if i == n { return 0 };
  var ok = 1;
  while i < n {
    let code = at(text, i);
    if not ctype.isdigit(code) { ok = 0 }; ;;数字的ascii编码从48-57
    i = i + 1
  };
  ok
};

let main = lmb () {
  ;; 种子：从time读取时间戳
  let args = io.arguments();
  let seed = time(null<handle>);
  mem.srand(seed);
  let secret = (mem.rand() % 100) + 1;

  say("我想好了一个 1..100 的整数，来猜猜看（空行退出）");
  var tries = 0;
  var playing = 1;
  while playing == 1 {
    write(io.stdout, "> ");
    let line = read_line(io.stdin);
    if line == null {
      say("");
      say("输入结束了，再见");
      playing = 0
    } else if line == "" {
      say("不玩了");
      playing = 0
    } else if is_number(line) == 0 {
      say("请输入 1..100 的整数")
    } else {
      let guess = parse_int(line);
      tries = tries + 1;
      if guess < secret {
        say("太小了")
      } else if guess > secret {
        say("太大了")
      } else {
        say(format("猜对了！答案是 {}，你用了 {} 次", [secret, tries]));
        playing = 0
      }
    }
  }
};

export main;