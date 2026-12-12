;; records.mud — 记录：字段集定死、引用语义、is 同一性、keys 插入序、match 不 panic。
let std = import("prelude");
let say = std.say;
let format = std.format;
let join = std.join;
let keys = std.keys;
let has_field = std.has_field;
let set_field = std.set_field;

let main = lmb () {
  let p = record[ x: 1, y: 2 ];
  say(format("{} {}", [p.x, p.y]));
  ;; let 只冻结绑定，不冻结内容
  p.x = 10;
  say(format("{} {}", [p.x, has_field(p, "z")]));
  set_field(p, "y", 5);
  say(format("{} {}", [p.y, join(keys(p), ",")]));
  ;; 复合值是引用：q 与 p 是同一个记录
  let q = p;
  q.x = 99;
  say(p.x);
  say(format("{} {}", [p is q, p is record[ x: 99 ]]));
  say(format("{} {}", [null is null, p is not null]));
  ;; 类型不符的模式只是不匹配，不是 panic
  say(match p { null -> "null", _ -> "record" })
};

export main;