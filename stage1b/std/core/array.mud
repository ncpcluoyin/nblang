;; std/core/array.mud — 定长数组 / 字符串原语（spec/02-builtins.md §3、§3.3）
;;
;; 职责：把 runtime(nbrt) 的数据原语搬成 nblang 名字。纯薄绑定，没有逻辑。
;; 依赖：无（只依赖 runtime；std/core 模块不写 c_link，02 §2；runtime 由
;;       构建脚本单独链接）。
;; 对应规范：02 §3 "runtime 契约"的 data 行 + 分组表 std/core/array 行。
;;
;; 定长是硬边界：arr 对应 C 数组，长度在构造时确定；可增长容器见
;; std/core/vec。len 用 value 角色，所以同时接受 str / arr / rec（02 §3.3）。
;; grow 返回**新数组**（语义纯函数），只增加长度，不能缩短（02 §3 数据表）。

let filled = c_bind_func("nb_filled",   [value, value], value);
let len    = c_bind_func("nb_len",      [value], value);
let at     = c_bind_func("nb_at",       [value, value], value);
let set_at = c_bind_func("nb_set_at",   [value, value, value], none);
let slice  = c_bind_func("nb_slice",    [value, value, value], value);
let grow   = c_bind_func("nb_arr_grow", [value, value], value);

;; 读但不 panic：越界返回 none()，否则 some(元素)。
let at_opt = c_bind_func("nb_at_opt", [value, value], value);

export filled, len, at, at_opt, get_or, first, last, min, max, sum, product, first_opt, last_opt, find_opt, find_last_opt, is_empty, reverse, reversed, unique, sort, sorted, swap, fill, index_of, last_index_of, contains, count, copy, concat, set_at, slice, grow;

let get_or = c_bind_func("nb_array_get_or", [value, value, value], value);

let first_opt = c_bind_func("nb_array_first_opt", [value], value);
let last_opt = c_bind_func("nb_array_last_opt", [value], value);

let is_empty = c_bind_func("nb_array_is_empty", [value], value);

let reverse = c_bind_func("nb_array_reverse", [value], none);

let swap = c_bind_func("nb_array_swap", [value, value, value], none);
let fill = c_bind_func("nb_array_fill", [value, value], none);

let index_of = c_bind_func("nb_array_index_of", [value, value], value);
let last_index_of = c_bind_func("nb_array_last_index_of", [value, value], value);
let contains = c_bind_func("nb_array_contains", [value, value], value);

let count = c_bind_func("nb_array_count", [value, value], value);
let copy = c_bind_func("nb_array_copy", [value], value);

let sort = c_bind_func("nb_array_sort", [value], none);

let first = c_bind_func("nb_array_first", [value], value);
let last = c_bind_func("nb_array_last", [value], value);

let min = c_bind_func("nb_array_min", [value], value);
let max = c_bind_func("nb_array_max", [value], value);

let sum = c_bind_func("nb_array_sum", [value], value);

let find_opt = c_bind_func("nb_array_find_opt", [value, value], value);

let find_last_opt = c_bind_func("nb_array_find_last_opt", [value, value], value);

let concat = c_bind_func("nb_array_concat", [value, value], value);

let sorted = c_bind_func("nb_array_sorted", [value], value);

let reversed = c_bind_func("nb_array_reversed", [value], value);

let product = c_bind_func("nb_array_product", [value], value);

let unique = c_bind_func("nb_array_unique", [value], value);
