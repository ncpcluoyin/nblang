;; std/core/vec.mud — 可增长数组：分块布局（spec/02-builtins.md §3.2.1）
;;
;; 形状（规范的一部分，keys(v) 与字段访问可观察）：
;;
;;     record[ blocks: [], size: 0 ]
;;
;; `blocks` 是块指针数组，每块固定 32 个元素；元素 i 在 blocks[i / 32][i % 32]。
;; `blocks` 的长度是高水位（pop 不缩回）。分块是为了让扩容只复制块指针，
;; 而不是像连续数组那样每次翻倍都留下整份旧缓冲区。
;;
;; 职责：new / push / pop / get / set / len / reserve / to_array。
;; 依赖：std/core/array（filled/len/at/set_at/grow）、runtime 的 nb_panic
;;       （本地私有绑定，不 import io，避免 io -> vec 与 vec -> io 成环）。
;; 对应规范：02 §3.2.1 的四条行为要点。

let array = import("std/core/array");

;; 私有 panic：vec 不 import io（io 反过来要 import vec），所以本地绑一个
;; 不导出的 nb_panic。与 string.mud 同一处理，理由见该文件头。
let panic = c_bind_func("nb_panic", [value], none);

;; 私有不导出的数据原语（v3.42，理由同 string.mud）：push/get/set 的内层
;; 循环每次都要读一块、写一个元素，绕道 array.at 就是每元素多两趟闭包调用。
let __at      = c_bind_func("nb_at",      [value, value], value);
let __set_at  = c_bind_func("nb_set_at",  [value, value, value], none);
let __len     = c_bind_func("nb_len",     [value], value);
let __filled  = c_bind_func("nb_filled",  [value, value], value);
let __grow    = c_bind_func("nb_arr_grow", [value, value], value);
let __to_arr = c_bind_func("nb_vec_to_arr", [value, value], value);

;; 块大小固定 32（02 §3.2.1）。
let __block = 32;

;; 空向量：blocks 是高水位块数组，size 是逻辑元素数。
let new = lmb ()<vec<T>> {
  record[ blocks: [], size: 0 ]
};

;; 追加一块（高水位 +1）；新块用 32 个 null 填满。
let __grow_blocks = lmb (let v<vec<T>>)<null> {
  let n = __len(v.blocks);
  let bigger = __grow(v.blocks, n + 1);
  __set_at(bigger, n, __filled(__block, null));
  v.blocks = bigger
};

;; 追加：runtime 快路径直接绑定（跨块时追加一块，并递增 size）。
let push = c_bind_func("nb_vec_push", [value, value], none);

;; 弹出最后一个元素；空向量 panic `vec: pop from empty`（02 §3.2.1）。
let pop = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { panic("vec: pop from empty") };
  v.size = v.size - 1;
  __at(__at(v.blocks, v.size >> 5), v.size & 31)
};

;; 读：自己查 [0, size)。不能指望 array.at：块内越界处是 null，会静默返回。
let get = lmb (let v<vec<T>>, let i<int>)<T> {
  if i < 0 or i >= v.size { panic("vec: index out of range") };
  __at(__at(v.blocks, i >> 5), i & 31)
};

;; 写：同样只允许 [0, size)。
let set = lmb (let v<vec<T>>, let i<int>, let x<T>)<null> {
  if i < 0 or i >= v.size { panic("vec: index out of range") };
  __set_at(__at(v.blocks, i >> 5), i & 31, x)
};

let len = lmb (let v<vec<T>>)<int> {
  v.size
};

;; 保证后续 n 次 push 不分配；容量已经够时什么都不做（02 §3.2.1）。
let reserve = lmb (let v<vec<T>>, let n<int>)<null> {
  let need = (v.size + n + (__block - 1)) >> 5;
  var have = __len(v.blocks);
  var blocks = v.blocks;
  if have < need {
    blocks = __grow(blocks, need);
    v.blocks = blocks
  };
  var i = 0;
  while i < need {
    if __at(blocks, i) is null {
      __set_at(blocks, i, __filled(__block, null))
    };
    i = i + 1
  }
};

;; 截到 size 的新数组：string.join(vec.to_array(v), "") 靠它。
let to_array = lmb (let v<vec<T>>)<arr<T>> {
  __to_arr(v.blocks, v.size)
};

;; 读但不 panic：越界返回 none()，否则 some(元素)。
let get_opt = lmb (let v<vec<T>>, let i<int>)<Option<T>> {
  if i < 0 or i >= v.size { record[has: 0] } else {
    record[has: 1, value: __at(__at(v.blocks, i >> 5), i & 31)]
  }
};

;; 弹出但不 panic：空向量返回 none()，否则返回 some(尾元素)。
let pop_opt = lmb (let v<vec<T>>)<Option<T>> {
  if v.size == 0 { record[has: 0] } else {
    v.size = v.size - 1;
    record[has: 1, value: __at(__at(v.blocks, v.size >> 5), v.size & 31)]
  }
};

export new, from_arr, push, pop, get, get_opt, get_or, first, last, first_opt, last_opt, set, len, reserve, to_array, pop_opt, insert_at, remove_at, is_empty, clear, fill, resize, extend, reverse, sort, sorted, min, max, sum, product, find_opt, find_last_opt, slice, clone, concat, swap, contains, unique, index_of, last_index_of, count, map_vec, filter_vec, reduce_vec, for_each_vec, any, all, find_index, filter, fold, find, zip, take, skip;


let get_or = lmb (let v<vec<T>>, let i<int>, let d<T>)<T> {
  if i < 0 or i >= v.size { d } else {
    __at(__at(v.blocks, i >> 5), i & 31)
  }
};

let first_opt = lmb (let v<vec<T>>)<Option<T>> {
  if v.size == 0 { record[has: 0] } else {
    record[has: 1, value: __at(__at(v.blocks, 0), 0)]
  }
};

let last_opt = lmb (let v<vec<T>>)<Option<T>> {
  if v.size == 0 { record[has: 0] } else {
    let s = v.size - 1;
    record[has: 1, value: __at(__at(v.blocks, s >> 5), s & 31)]
  }
};

let is_empty = lmb (let v<vec<T>>)<int> {
  if v.size == 0 { 1 } else { 0 }
};

let clear = lmb (let v<vec<T>>)<null> {
  v.size = 0;
  null
};

let extend = lmb (let v<vec<T>>, let xs<arr<T>>)<null> {
  let n = __len(xs);
  var i = 0;
  while i < n {
    push(v, __at(xs, i));
    i = i + 1
  };
  null
};

let reverse = lmb (let v<vec<T>>)<null> {
  let n = v.size;
  var i = 0;
  var j = n - 1;
  while i < j {
    let bi = __at(v.blocks, i >> 5);
    let bj = __at(v.blocks, j >> 5);
    let ii = i & 31;
    let jj = j & 31;
    let a = __at(bi, ii);
    let b = __at(bj, jj);
    __set_at(bi, ii, b);
    __set_at(bj, jj, a);
    i = i + 1;
    j = j - 1
  };
  null
};

let contains = lmb (let v<vec<T>>, let x<T>)<int> {
  let n = v.size;
  var i = 0;
  while i < n {
    let bi = __at(v.blocks, i >> 5);
    if __at(bi, i & 31) == x { return 1 };
    i = i + 1
  };
  0
};

let index_of = lmb (let v<vec<T>>, let x<T>)<int> {
  let n = v.size;
  var i = 0;
  while i < n {
    let bi = __at(v.blocks, i >> 5);
    if __at(bi, i & 31) == x { return i };
    i = i + 1
  };
  -1
};

let count = lmb (let v<vec<T>>, let x<T>)<int> {
  let n = v.size;
  var i = 0;
  var c = 0;
  while i < n {
    let bi = __at(v.blocks, i >> 5);
    if __at(bi, i & 31) == x { c = c + 1 };
    i = i + 1
  };
  c
};

let remove_at = lmb (let v<vec<T>>, let i<int>)<T> {
  if i < 0 or i >= v.size { panic("vec: index out of range") };
  let old = get(v, i);
  var j = i;
  while j < v.size - 1 {
    set(v, j, get(v, j + 1));
    j = j + 1
  };
  v.size = v.size - 1;
  old
};

let swap = lmb (let v<vec<T>>, let i<int>, let j<int>)<null> {
  let n = v.size;
  if i < 0 or i >= n or j < 0 or j >= n { panic("vec: index out of range") };
  let a = get(v, i);
  let b = get(v, j);
  set(v, i, b);
  set(v, j, a);
  null
};

let last_index_of = lmb (let v<vec<T>>, let x<T>)<int> {
  var i = v.size - 1;
  while i >= 0 {
    let bi = __at(v.blocks, i >> 5);
    if __at(bi, i & 31) == x { return i };
    i = i - 1
  };
  -1
};

let insert_at = lmb (let v<vec<T>>, let i<int>, let x<T>)<null> {
  if i < 0 or i > v.size { panic("vec: index out of range") };
  push(v, x);
  var j = v.size - 1;
  while j > i {
    set(v, j, get(v, j - 1));
    j = j - 1
  };
  set(v, i, x);
  null
};

let sort = lmb (let v<vec<T>>)<null> {
  let n = v.size;
  var i = 1;
  while i < n {
    let key = get(v, i);
    var j = i - 1;
    while j >= 0 {
      let cur = get(v, j);
      if cur <= key { break };
      set(v, j + 1, cur);
      j = j - 1
    };
    set(v, j + 1, key);
    i = i + 1
  };
  null
};

let fill = lmb (let v<vec<T>>, let x<T>)<null> {
  let n = v.size;
  var i = 0;
  while i < n {
    set(v, i, x);
    i = i + 1
  };
  null
};

let resize = lmb (let v<vec<T>>, let n<int>, let x<T>)<null> {
  if n < 0 { panic("vec: negative size") };
  while v.size > n { pop(v) };
  while v.size < n { push(v, x) };
  null
};

let sorted = lmb (let v<vec<T>>)<vec<T>> {
  let out = new();
  let n = v.size;
  var i = 0;
  while i < n {
    push(out, get(v, i));
    i = i + 1
  };
  sort(out);
  out
};

let first = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { panic("vec: empty") };
  get(v, 0)
};

let last = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { panic("vec: empty") };
  get(v, v.size - 1)
};

let min = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { panic("vec: empty") };
  var m = get(v, 0);
  var i = 1;
  while i < v.size {
    let x = get(v, i);
    if x < m { m = x };
    i = i + 1
  };
  m
};

let max = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { panic("vec: empty") };
  var m = get(v, 0);
  var i = 1;
  while i < v.size {
    let x = get(v, i);
    if x > m { m = x };
    i = i + 1
  };
  m
};

let slice = lmb (let v<vec<T>>, let from<int>, let to<int>)<vec<T>> {
  let n = v.size;
  if from < 0 or to < from or to > n { panic("vec: slice out of range") };
  let out = new();
  var i = from;
  while i < to {
    push(out, get(v, i));
    i = i + 1
  };
  out
};

let sum = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { return 0 };
  var total = get(v, 0);
  var i = 1;
  while i < v.size {
    total = total + get(v, i);
    i = i + 1
  };
  total
};

let clone = lmb (let v<vec<T>>)<vec<T>> {
  let out = new();
  let n = v.size;
  var i = 0;
  while i < n {
    push(out, get(v, i));
    i = i + 1
  };
  out
};

let concat = lmb (let v<vec<T>>, let other<vec<T>>)<vec<T>> {
  let out = clone(v);
  let n = other.size;
  var i = 0;
  while i < n {
    push(out, get(other, i));
    i = i + 1
  };
  out
};

let find_opt = lmb (let v<vec<T>>, let x<T>)<Option<T>> {
  let n = v.size;
  var i = 0;
  while i < n {
    let cur = get(v, i);
    if cur == x { return record[has: 1, value: cur] };
    i = i + 1
  };
  record[has: 0]
};

let find_last_opt = lmb (let v<vec<T>>, let x<T>)<Option<T>> {
  var i = v.size - 1;
  while i >= 0 {
    let cur = get(v, i);
    if cur == x { return record[has: 1, value: cur] };
    i = i - 1
  };
  record[has: 0]
};

let product = lmb (let v<vec<T>>)<T> {
  if v.size == 0 { return 1 };
  var total = get(v, 0);
  var i = 1;
  while i < v.size {
    total = total * get(v, i);
    i = i + 1
  };
  total
};

let unique = lmb (let v<vec<T>>)<vec<T>> {
  let out = new();
  let n = v.size;
  var i = 0;
  while i < n {
    let x = get(v, i);
    if contains(out, x) == 0 { push(out, x) };
    i = i + 1
  };
  out
};

let map_vec = lmb (let v<vec<T>>, let f<fn(T) -> U>)<vec<U>> {
  let out<vec<U>> = new();
  let n = len(v);
  var i = 0;
  while i < n {
    push(out, f(get(v, i)));
    i = i + 1
  };
  out
};

let filter_vec = lmb (let v<vec<T>>, let pred<fn(T) -> int>)<vec<T>> {
  let out<vec<T>> = new();
  let n = len(v);
  var i = 0;
  while i < n {
    let x<T> = get(v, i);
    if pred(x) != 0 { push(out, x) };
    i = i + 1
  };
  out
};

let reduce_vec = lmb (let v<vec<T>>, let init<U>, let f<fn(U, T) -> U>)<U> {
  var acc<U> = init;
  let n = len(v);
  var i = 0;
  while i < n {
    acc = f(acc, get(v, i));
    i = i + 1
  };
  acc
};

let for_each_vec = lmb (let v<vec<T>>, let f<fn(T) -> null>)<null> {
  let n = len(v);
  var i = 0;
  while i < n {
    f(get(v, i));
    i = i + 1
  };
  null
};

let any = lmb (let v<vec<T>>, let pred<fn(T) -> int>)<int> {
  let n = len(v);
  var i = 0;
  while i < n {
    if pred(get(v, i)) != 0 { return 1 };
    i = i + 1
  };
  0
};

let all = lmb (let v<vec<T>>, let pred<fn(T) -> int>)<int> {
  let n = len(v);
  var i = 0;
  while i < n {
    if pred(get(v, i)) == 0 { return 0 };
    i = i + 1
  };
  1
};

let find_index = lmb (let v<vec<T>>, let pred<fn(T) -> int>)<int> {
  let n = len(v);
  var i = 0;
  while i < n {
    if pred(get(v, i)) != 0 { return i };
    i = i + 1
  };
  -1
};

let from_arr = lmb (let xs<arr<T>>)<vec<T>> {
  let out<vec<T>> = new();
  let n = array.len(xs);
  var i = 0;
  while i < n {
    push(out, array.at(xs, i));
    i = i + 1
  };
  out
};

let filter = lmb (let v<vec<T>>, let pred<fn(T) -> int>)<vec<T>> {
  filter_vec(v, pred)
};

let fold = lmb (let v<vec<T>>, let init<U>, let f<fn(U, T) -> U>)<U> {
  reduce_vec(v, init, f)
};

let find = lmb (let v<vec<T>>, let pred<fn(T) -> int>)<Option<T>> {
  let n = len(v);
  var i = 0;
  while i < n {
    let cur<T> = get(v, i);
    if pred(cur) != 0 { return record[has: 1, value: cur] };
    i = i + 1
  };
  record[has: 0]
};

let zip = lmb<A, B>(let a<vec<A>>, let b<vec<B>>)<vec<record[first: A, second: B]>> {
  let na = len(a);
  let nb = len(b);
  let n = if na < nb { na } else { nb };
  let out<vec<record[first: A, second: B]>> = new();
  var i = 0;
  while i < n {
    push(out, record[first: get(a, i), second: get(b, i)]);
    i = i + 1
  };
  out
};

let take = lmb (let v<vec<T>>, let k<int>)<vec<T>> {
  let n = len(v);
  let end = if k < 0 { 0 } else if k > n { n } else { k };
  let out<vec<T>> = new();
  var i = 0;
  while i < end {
    push(out, get(v, i));
    i = i + 1
  };
  out
};

let skip = lmb (let v<vec<T>>, let k<int>)<vec<T>> {
  let n = len(v);
  var i = if k < 0 { 0 } else { k };
  let out<vec<T>> = new();
  while i < n {
    push(out, get(v, i));
    i = i + 1
  };
  out
};
