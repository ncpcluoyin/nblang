;; std/core/bytes.mud — 紧凑二进制缓冲与大小端编解码（基于 GC 管理的 NbStr，1 字节/元素）
;;
;; 支持：
;;   * 分配与切片：new / fill / len / get / set / slice / concat / from_str / to_str
;;   * 大小端读写：read_u16_le / read_u16_be / read_u32_le / read_u32_be /
;;                 read_u64_le / read_u64_be / read_f32_le / read_f64_le 及对应 write_*
;;   * 十六进制编解码：to_hex / from_hex
;;
;; 可直接配合 `io.read_fd` / `io.write_fd` / `fs.read_file` / `fs.write_file` 使用（零拷贝）。

let __new          = c_bind_func("nb_bin_new",     [value], value);
let __fill         = c_bind_func("nb_bin_fill",    [value, value], value);
let __len          = c_bind_func("nb_bin_len",     [value], value);
let __get          = c_bind_func("nb_bin_get",     [value, value], value);
let __set          = c_bind_func("nb_bin_set",     [value, value, value], none);
let __slice        = c_bind_func("nb_bin_slice",   [value, value, value], value);
let __concat       = c_bind_func("nb_bin_concat",  [value, value], value);

let __read_u16_le  = c_bind_func("nb_bin_ru16_le", [value, value], value);
let __read_u16_be  = c_bind_func("nb_bin_ru16_be", [value, value], value);
let __read_u32_le  = c_bind_func("nb_bin_ru32_le", [value, value], value);
let __read_u32_be  = c_bind_func("nb_bin_ru32_be", [value, value], value);
let __read_u64_le  = c_bind_func("nb_bin_ru64_le", [value, value], value);
let __read_u64_be  = c_bind_func("nb_bin_ru64_be", [value, value], value);
let __read_f32_le  = c_bind_func("nb_bin_rf32_le", [value, value], value);
let __read_f64_le  = c_bind_func("nb_bin_rf64_le", [value, value], value);

let __write_u16_le = c_bind_func("nb_bin_wu16_le", [value, value, value], none);
let __write_u16_be = c_bind_func("nb_bin_wu16_be", [value, value, value], none);
let __write_u32_le = c_bind_func("nb_bin_wu32_le", [value, value, value], none);
let __write_u32_be = c_bind_func("nb_bin_wu32_be", [value, value, value], none);
let __write_u64_le = c_bind_func("nb_bin_wu64_le", [value, value, value], none);
let __write_u64_be = c_bind_func("nb_bin_wu64_be", [value, value, value], none);
let __write_f32_le = c_bind_func("nb_bin_wf32_le", [value, value, value], none);
let __write_f64_le = c_bind_func("nb_bin_wf64_le", [value, value, value], none);

let __to_hex       = c_bind_func("nb_bin_to_hex",  [value], value);
let __from_hex     = c_bind_func("nb_bin_from_hex", [value], value);

let new = lmb (let n<int>)<str> { __new(n)<str> };
let fill = lmb (let n<int>, let val<int>)<str> { __fill(n, val)<str> };
let len = lmb (let b<str>)<int> { __len(b)<int> };
let get = lmb (let b<str>, let i<int>)<int> { __get(b, i)<int> };
let set = lmb (let b<str>, let i<int>, let val<int>)<null> { __set(b, i, val) };
let slice = lmb (let b<str>, let start<int>, let end<int>)<str> { __slice(b, start, end)<str> };
let concat = lmb (let a<str>, let b<str>)<str> { __concat(a, b)<str> };

let read_u16_le = lmb (let b<str>, let off<int>)<int> { __read_u16_le(b, off)<int> };
let read_u16_be = lmb (let b<str>, let off<int>)<int> { __read_u16_be(b, off)<int> };
let read_u32_le = lmb (let b<str>, let off<int>)<int> { __read_u32_le(b, off)<int> };
let read_u32_be = lmb (let b<str>, let off<int>)<int> { __read_u32_be(b, off)<int> };
let read_u64_le = lmb (let b<str>, let off<int>)<u64> { __read_u64_le(b, off)<u64> };
let read_u64_be = lmb (let b<str>, let off<int>)<u64> { __read_u64_be(b, off)<u64> };
let read_f32_le = lmb (let b<str>, let off<int>)<float> { __read_f32_le(b, off)<float> };
let read_f64_le = lmb (let b<str>, let off<int>)<float> { __read_f64_le(b, off)<float> };

let write_u16_le = lmb (let b<str>, let off<int>, let v<int>)<null> { __write_u16_le(b, off, v) };
let write_u16_be = lmb (let b<str>, let off<int>, let v<int>)<null> { __write_u16_be(b, off, v) };
let write_u32_le = lmb (let b<str>, let off<int>, let v<int>)<null> { __write_u32_le(b, off, v) };
let write_u32_be = lmb (let b<str>, let off<int>, let v<int>)<null> { __write_u32_be(b, off, v) };
let write_u64_le = lmb (let b<str>, let off<int>, let v<u64>)<null> { __write_u64_le(b, off, v) };
let write_u64_be = lmb (let b<str>, let off<int>, let v<u64>)<null> { __write_u64_be(b, off, v) };
let write_f32_le = lmb (let b<str>, let off<int>, let v<float>)<null> { __write_f32_le(b, off, v) };
let write_f64_le = lmb (let b<str>, let off<int>, let v<float>)<null> { __write_f64_le(b, off, v) };

let to_hex = lmb (let b<str>)<str> { __to_hex(b)<str> };
let from_hex = lmb (let h<str>)<str> { __from_hex(h)<str> };

let from_str = lmb (let s<str>)<str> { s };
let to_str   = lmb (let b<str>)<str> { b };

export new, fill, len, get, set, slice, concat, from_str, to_str,
       read_u16_le, read_u16_be, read_u32_le, read_u32_be,
       read_u64_le, read_u64_be, read_f32_le, read_f64_le,
       write_u16_le, write_u16_be, write_u32_le, write_u32_be,
       write_u64_le, write_u64_be, write_f32_le, write_f64_le,
       to_hex, from_hex;
