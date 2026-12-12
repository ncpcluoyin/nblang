;; fib.mud — 递归、循环、模块别名。
let io = import("std/core/io");
let say = io.say;

;; 命名函数就是 let 绑定一个 lmb；函数体在调用时才查名字，所以能递归。
let fib = lmb (let n) {
  if n < 2 { n } else { fib(n - 1) + fib(n - 2) }
};

let main = lmb () {
  var i = 0;
  while i < 10 {
    say(fib(i));
    i = i + 1
  }
};

export fib, main;