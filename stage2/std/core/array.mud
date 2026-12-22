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

export filled, len, at, at_opt, get_or, first, last, min, max, sum, product, first_opt, last_opt, find_opt, find_last_opt, is_empty, reverse, reversed, unique, sort, sorted, swap, fill, index_of, last_index_of, contains, count, copy, concat, set_at, slice, grow, map_arr, filter, reduce, for_each, any, all, find_index;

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

;; map_arr：对每个元素应用 f，返回新数组。
let map_arr = lmb (let xs<arr<T>>, let f<fn(T) -> U>)<arr<U>> {
  let n = len(xs);
  if n == 0 { return [] };
  let out<arr<U>> = filled(n, f(at(xs, 0)));
  var i = 1;
  while i < n {
    set_at(out, i, f(at(xs, i)));
    i = i + 1
  };
  out
};

;; filter：保留 pred 为真的元素，返回新数组。
let filter = lmb (let xs<arr<T>>, let pred<fn(T) -> int>)<arr<T>> {
  let n = len(xs);
  var count_ok = 0;
  var i = 0;
  while i < n {
    if pred(at(xs, i)) != 0 { count_ok = count_ok + 1 };
    i = i + 1
  };
  let out<arr<T>> = slice(xs, 0, count_ok);
  var k = 0;
  i = 0;
  while i < n {
    if pred(at(xs, i)) != 0 {
      set_at(out, k, at(xs, i));
      k = k + 1
    };
    i = i + 1
  };
  out
};

;; reduce：从左到右累积。
let reduce = lmb (let xs<arr<T>>, let init<U>, let f<fn(U, T) -> U>)<U> {
  var acc<U> = init;
  let n = len(xs);
  var i = 0;
  while i < n {
    acc = f(acc, at(xs, i));
    i = i + 1
  };
  acc
};

;; for_each：依次调用 f，返回 null。
let for_each = lmb (let xs<arr<T>>, let f<fn(T) -> null>)<null> {
  let n = len(xs);
  var i = 0;
  while i < n {
    f(at(xs, i));
    i = i + 1
  };
  null
};

let any = lmb (let xs<arr<T>>, let pred<fn(T) -> int>)<int> {
  let n = len(xs);
  var i = 0;
  while i < n {
    if pred(at(xs, i)) != 0 { return 1 };
    i = i + 1
  };
  0
};

let all = lmb (let xs<arr<T>>, let pred<fn(T) -> int>)<int> {
  let n = len(xs);
  var i = 0;
  while i < n {
    if pred(at(xs, i)) == 0 { return 0 };
    i = i + 1
  };
  1
};

let find_index = lmb (let xs<arr<T>>, let pred<fn(T) -> int>)<int> {
  let n = len(xs);
  var i = 0;
  while i < n {
    if pred(at(xs, i)) != 0 { return i };
    i = i + 1
  };
  -1
};
