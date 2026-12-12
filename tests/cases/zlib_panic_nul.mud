;; 运行期 panic：str 实参内含 \0，传给 C 会静默截断，所以直接 panic。
;; 名字以 zlib 开头：机器上没有 zlib 开发包时测试运行器会 SKIP 这个用例。
let std = import("prelude");
let zlib = import("std/c/zlib");
let say = std.say;

let main = lmb () {
  say(zlib.crc32(0, "a\0b"))
};

export main;