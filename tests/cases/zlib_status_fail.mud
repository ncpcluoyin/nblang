;; zlib_status_fail.mud — 返回角色 status 的非 0 分支：
;; panic "c function <符号> failed: <码>"（07 §3、01 §9.5）。
;;
;; compress2 的级别超过 9 时返回 Z_STREAM_ERROR（-2）。
;; 机器上没有 zlib 开发包时由测试运行器 SKIP（名字以 zlib 开头）。
let std = import("prelude");
let z = import("zstatus");
let say = std.say;

let main = lmb () {
  z.compress_status(4096, "hello", 100);
  say("unreachable")
};

export main;