;; zlib.mud — 可选的第三方 C 库绑定：crc32 与 deflate 压缩。
;; 机器上没有 zlib 开发包时，测试运行器会把这个用例标成 SKIP。
;;
;; 实参顺序 = 角色顺序 = C 形参顺序（07 §2）。compress2 的 C 签名是
;;   (Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen, int level)
;; 所以语言调用写作 compress2(容量, 源串, 级别)。
let std = import("prelude");
let z = import("std/c/zlib");
let say = std.say;
let format = std.format;
let len = std.len;

let main = lmb () {
  ;; crc32(0, "hello") 的确定值
  say(z.crc32(0, "hello"));
  ;; 返回角色 bytes：out_bytes 的写回长度就是压缩后字节数
  let packed = z.compress2(4096, "hello hello hello hello", 6);
  say(format("{} {}", [len(packed) > 0, len(packed) < 23]))
};

export main;