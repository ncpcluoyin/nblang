;; 运行期 panic：handle! 的 NULL 视为失败。
let std = import("prelude");
let mem = import("std/c/stdlib");
let say = std.say;

let main = lmb () {
  ;; 申请一个不可能成功的尺寸：malloc 返回 NULL，handle! 直接 panic。
  let block = mem.malloc(-1);
  say(block is null)
};

export main;