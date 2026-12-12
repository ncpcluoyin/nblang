;; control.mud — if/while/for/match、守卫、break/continue、块的值。
let std = import("prelude");
let say = std.say;
let format = std.format;
let type_of = std.type_of;

let classify = lmb (let n) {
  if n < 0 { "negative" } else if n == 0 { "zero" } else { "positive" }
};

let describe = lmb (let v) {
  match v {
    0      -> "zero",
    "hi"   -> "greeting",
    null   -> "nothing",
    _      -> "other",
  }
};

let sign = lmb (let n) {
  match 0 {
    _ if n < 0  -> -1,
    _ if n == 0 -> 0,
    _           -> 1,
  }
};

let main = lmb () {
  say(format("{} {} {}", [classify(-1), classify(0), classify(1)]));
  say(format("{} {} {} {}", [describe(0), describe("hi"), describe(null), describe(3.5)]));
  say(format("{} {} {}", [sign(-5), sign(0), sign(5)]));

  ;; for + break / continue
  var total = 0;
  for let v in [1, 2, 3, 4, 5] {
    if v == 2 { continue };
    if v == 5 { break };
    total = total + v
  };
  say(total);

  ;; while：条件每轮重新求值
  var i = 0;
  while i < 3 {
    say(i);
    i = i + 1
  };

  ;; 块的值 = 最后一个不带分号的表达式
  let value = { let y = 3; y };
  let dumped = { let y = 3; y; };
  say(format("{} {}", [value, type_of(dumped)]));
  ;; 空块与 if 无 else 都是 null
  say(format("{} {}", [type_of({}), type_of(if 0 { 1 })]));
  ;; return 无值给 null；match 无命中给 null
  say(format("{} {}", [type_of(return_null(1)), return_null(-1)]));
  say(type_of(match 3.5 { 0 -> 0, null -> 1 }))
};

;; 提前 return（不带值）→ null
let return_null = lmb (let n) {
  if n > 0 { return };
  5
};

export main;