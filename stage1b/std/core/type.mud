;; std/core/type.mud — 类型查询与数值转换原语（spec/02-builtins.md §3）
;;
;; 职责：把 runtime(nbrt) 的 type_of / to_float / to_int 搬成 nblang 名字。
;; 依赖：无（只依赖 runtime；std/core 模块不写 c_link，02 §2）。
;; 对应规范：02 §3 分组表的 std/core/type 行；返回值语义见 02 §3 字符串表。
;;
;; 注意：这三个原语**不**包含 to_string —— 规范把 to_string 整段搬进了
;; std/core/string（02 §3.3），runtime 只留 to_string_float。

let type_of  = c_bind_func("nb_type_of",  [value], value);
let to_float = c_bind_func("nb_to_float", [value], value);
let to_int   = c_bind_func("nb_to_int",   [value], value);
let is_int = c_bind_func("nb_is_int", [value], value);
let is_float = c_bind_func("nb_is_float", [value], value);
let is_str = c_bind_func("nb_is_str", [value], value);
let is_arr = c_bind_func("nb_is_arr", [value], value);
let is_rec = c_bind_func("nb_is_rec", [value], value);
let is_null = c_bind_func("nb_is_null", [value], value);
let is_function = c_bind_func("nb_is_function", [value], value);
let is_num = c_bind_func("nb_is_num", [value], value);
let is_handle = c_bind_func("nb_is_handle", [value], value);

export type_of, to_float, to_int, is_int, is_float, is_str, is_arr, is_rec, is_null, is_function, is_num, is_handle;