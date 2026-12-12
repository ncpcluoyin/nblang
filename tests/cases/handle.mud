;; handle.mud — handle 是第 7 种值：只能由 c_bind_func 产生、只能传给 c_bind_func。
let std = import("prelude");
let mem = import("std/c/stdlib");
let say = std.say;
let format = std.format;
let type_of = std.type_of;

let main = lmb () {
  let block = mem.malloc(16);
  say(type_of(block));
  say(format("{} {}", [block is not null, block is null]));
  mem.free(block);
  ;; 关闭后值仍然是 handle，只是内部指针为空；本用例不再使用它。
  say(type_of(block))
};

export main;