;; zlib_status.mud — 返回角色 status：成功（0）给 null。
;; 机器上没有 zlib 开发包时由测试运行器 SKIP。
let std = import("prelude");
let z = import("zstatus");
let say = std.say;
let format = std.format;
let type_of = std.type_of;

let main = lmb () {
  let result = z.compress_status(4096, "hello hello hello", 6);
  say(format("{} {}", [type_of(result), result is null]))
};

export main;