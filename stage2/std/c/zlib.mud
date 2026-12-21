;; std/c/zlib.mud — zlib 绑定（spec/10-std-c.md §2）
;;
;; 职责：crc32 / compress2 / uncompress。
;; 依赖：外部 C 库 zlib.h / libz。
;; 对应规范：10 §2 的 zlib 一节；参数角色见 07 §2，int ↔ int64_t 见 07 §4。
;;
;; 角色表的顺序 = C 形参顺序 = 语言实参顺序：
;;   out_bytes -> (char *, size_t *)  一个语言实参作容量
;;   str       -> (const char *, size_t)
;;   int       -> int64_t
;; compress2 的 C 签名是 (dest, destLen, source, sourceLen, level)，所以语言
;; 调用写作 compress2(容量, 源串, 级别)；uncompress 同理
;; uncompress(容量, 源串)。
;;
;; 返回角色 bytes：缓冲区里写回的 destLen 才是有效长度（交给 nb_str_take）。
;; crc32 的 C 返回值是 uLong，按 10 §2 用 int 角色（标量返回）；写成 value
;; 会把一个整数当 16 字节 NbVal 解读，行为未定义。

c_header "zlib.h";
c_link "z";

let crc32      = c_bind_func("crc32",      [int, str], int);
let compress2  = c_bind_func("compress2",  [out_bytes, str, int], bytes);
let uncompress = c_bind_func("uncompress", [out_bytes, str], bytes);

export crc32, compress2, uncompress;