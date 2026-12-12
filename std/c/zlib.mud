;; std/c/zlib.mud — zlib 绑定（spec/07-ffi.md §1、§2；08 §8 示例）
;;
;; 职责：crc32 / compress2 / uncompress。
;; 依赖：外部 C 库 zlib.h / libz。
;; 对应规范：07 §2 角色展开 ——
;;   out_bytes -> (char *, size_t *)  一个语言实参作容量
;;   str       -> (const char *, size_t)
;;   int       -> long
;; 角色表的顺序 = C 形参顺序 = 语言实参顺序。compress2 的 C 签名是
;; (dest, destLen, source, sourceLen, level)，所以语言调用写作
;;   compress2(容量, 源串, 级别)
;; uncompress 同理：uncompress(dest, destLen, source, sourceLen)。
;;
;; 返回角色 bytes：缓冲区里 out_len 长度的字节交给 nb_str_take。
;; crc32 的 C 返回值是 uLong，这里用 int 返回角色取最低 long 位（任务
;; 指定的绑定形态；返回值语义按"校验和的数值"用，不当作字节串）。

c_header "zlib.h";
c_link "z";

let crc32      = c_bind_func("crc32",      [int, str], int);
let compress2  = c_bind_func("compress2",  [out_bytes, str, int], bytes);
let uncompress = c_bind_func("uncompress", [out_bytes, str], bytes);

export crc32, compress2, uncompress;