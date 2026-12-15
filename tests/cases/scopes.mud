;; scopes.mud — 作用域遮蔽、块尾分号规则、引用语义、var 同类型改值。
let std = import("prelude");
let say = std.say;
let format = std.format;
let type_of = std.type_of;

let outer = 1;

let main = lmb () {
  say(outer);
  ;; 内层块可以遮蔽外层名字
  {
    let outer = 2;
    say(outer)
  };
  say(outer);

  ;; let 只读、var 可写；var 是固定类型的可变绑定（不能换类型）
  var x = 1;
  x = 2;
  say(format("{} {}", [x, type_of(x)]));

  ;; 右侧可以引用自己（槽位先建立）
  let self = 5;
  say(self);

  ;; 每轮新建的循环变量
  var sum = 0;
  for let v in [1, 2, 3] { sum = sum + v };
  say(sum)
};

export main;