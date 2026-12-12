;; handle_null.mud — 返回角色 handle：C 的 NULL 转成语言 null，不 panic。
let std = import("prelude");
let mem = import("mem_null");
let say = std.say;
let format = std.format;

let main = lmb () {
  ;; 不可能成功的尺寸 -> NULL -> null
  let nothing = mem.malloc(-1);
  say(format("{} {}", [nothing is null, nothing is not null]))
};

export main;