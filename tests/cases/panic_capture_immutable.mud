;; 运行期 panic：闭包捕获的 let 槽位仍然只读。
let std = import("prelude");
let say = std.say;

let make = lmb () {
  let x = 1;
  lmb () { x = 2; x }
};

let main = lmb () {
  let f = make();
  say(f())
};

export main;