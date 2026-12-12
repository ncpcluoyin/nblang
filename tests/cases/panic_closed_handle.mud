;; 运行期 panic：ffi —— handle 关闭后再使用。
let std = import("prelude");
let mem = import("std/c/stdlib");
let say = std.say;

let main = lmb () {
  let block = mem.malloc(16);
  mem.free(block);
  ;; close 类函数调用成功后 runtime 会把内部指针置空，再次使用即 panic。
  mem.free(block);
  say("unreachable")
};

export main;