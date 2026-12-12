;; closures.mud — 闭包：捕获引用、每轮新建、var 参数、递归与相互递归。
let std = import("prelude");
let say = std.say;
let format = std.format;

;; 捕获是引用：两个闭包共享同一个 n
let make_counter = lmb () {
  var n = 0;
  record[
    get: lmb () { n },
    set: lmb (let v) { n = v },
    inc: lmb () { n = n + 1; n },
  ]
};

;; var 参数可在函数体里改
let bump = lmb (var x) { x = x + 1; x };

;; 递归：槽位先建立、后求值右侧
let fact = lmb (let n) { if n < 2 { 1 } else { n * fact(n - 1) } };

;; 相互递归：名字在调用时才查
let even = lmb (let n) { if n == 0 { 1 } else { odd(n - 1) } };
let odd = lmb (let n) { if n == 0 { 0 } else { even(n - 1) } };

;; 捕获是引用：闭包看到变量的最终值，而不是定义时的快照
let make_late = lmb () {
  var i = 0;
  let read = lmb () { i };
  while i < 3 { i = i + 1 };
  read
};

let main = lmb () {
  let c = make_counter();
  c.inc();
  c.inc();
  say(format("{} {}", [c.get(), c.inc()]));
  c.set(10);
  say(c.get());
  say(format("{} {}", [bump(1), bump(41)]));
  say(format("{} {}", [fact(5), fact(10)]));
  say(format("{} {}", [even(10), odd(7)]));
  say(make_late()())
};

export main;