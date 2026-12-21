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

;; 块大小固定 32（02 §3.2.1）。
let __block = 32;

;; 空向量：blocks 是高水位块数组，size 是逻辑元素数。
let new = lmb () {
  record[ blocks: [], size: 0 ]
};

;; 追加一块（高水位 +1）；新块用 32 个 null 填满。
let __grow_blocks = lmb (let v) {
  let n = __len(v.blocks);
  let bigger = __grow(v.blocks, n + 1);
  __set_at(bigger, n, __filled(__block, null));
  v.blocks = bigger
};

;; 追加：只在跨块时追加一块，然后写 size 位置并递增。
let push = lmb (let v, let x) {
  ;; v4: runtime 快路径（保持行号不变）
  __push(v, x);
  null
};

;; 弹出最后一个元素；空向量 panic `vec: pop from empty`（02 §3.2.1）。
let pop = lmb (let v) {
  if v.size == 0 { panic("vec: pop from empty") };
  v.size = v.size - 1;
  __at(__at(v.blocks, v.size / __block), v.size % __block)
};

;; 读：自己查 [0, size)。不能指望 array.at：块内越界处是 null，会静默返回。
let get = lmb (let v, let i) {
  if i < 0 or i >= v.size { panic("vec: index out of range") };
  __at(__at(v.blocks, i / __block), i % __block)
};

;; 写：同样只允许 [0, size)。
let set = lmb (let v, let i, let x) {
  if i < 0 or i >= v.size { panic("vec: index out of range") };
  __set_at(__at(v.blocks, i / __block), i % __block, x)
};

let len = lmb (let v) {
  v.size
};

;; 保证后续 n 次 push 不分配；容量已经够时什么都不做（02 §3.2.1）。
let reserve = lmb (let v, let n) {
  let need = (v.size + n + (__block - 1)) / __block;
  var have = __len(v.blocks);
  if have < need {
    let blocks = __grow(v.blocks, need);
    var i = have;
    while i < need {
      __set_at(blocks, i, __filled(__block, null));
      i = i + 1
    };
    v.blocks = blocks
  }
};

;; 截到 size 的新数组：string.join(vec.to_array(v), "") 靠它。
let to_array = lmb (let v) {
  __to_arr(v.blocks, v.size)
};

;; 读但不 panic：越界返回 none()，否则 some(元素)。
let get_opt = lmb (let v, let i) {
  if i < 0 or i >= v.size { record[has: 0] } else {
    record[has: 1, value: __at(__at(v.blocks, i / __block), i % __block)]
  }
};

;; 弹出但不 panic：空向量返回 none()，否则返回 some(尾元素)。
let pop_opt = lmb (let v) {
  if v.size == 0 { record[has: 0] } else {
    v.size = v.size - 1;
    record[has: 1, value: __at(__at(v.blocks, v.size / __block), v.size % __block)]
  }
};

export new, push, pop, get, get_opt, get_or, first, last, first_opt, last_opt, set, len, reserve, to_array, pop_opt, insert_at, remove_at, is_empty, clear, fill, resize, extend, reverse, sort, sorted, min, max, sum, product, find_opt, find_last_opt, slice, clone, concat, swap, contains, unique, index_of, last_index_of, count;

let __to_arr = c_bind_func("nb_vec_to_arr", [value, value], value);

let __push = c_bind_func("nb_vec_push", [value, value], none);

let get_or = lmb (let v, let i, let d) {
  if i < 0 or i >= v.size { d } else {
    __at(__at(v.blocks, i / __block), i % __block)
  }
};

let first_opt = lmb (let v) {
  if v.size == 0 { record[has: 0] } else {
    record[has: 1, value: __at(__at(v.blocks, 0), 0)]
  }
};

let last_opt = lmb (let v) {
  if v.size == 0 { record[has: 0] } else {
    let s = v.size - 1;
    record[has: 1, value: __at(__at(v.blocks, s / __block), s % __block)]
  }
};

let is_empty = lmb (let v) {
  if v.size == 0 { 1 } else { 0 }
};

let clear = lmb (let v) {
  v.size = 0;
  null
};

let extend = lmb (let v, let xs) {
  let n = __len(xs);
  var i = 0;
  while i < n {
    push(v, __at(xs, i));
    i = i + 1
  };
  null
};

let reverse = lmb (let v) {
  let n = v.size;
  var i = 0;
  var j = n - 1;
  while i < j {
    let bi = __at(v.blocks, i / __block);
    let bj = __at(v.blocks, j / __block);
    let ii = i % __block;
    let jj = j % __block;
    let a = __at(bi, ii);
    let b = __at(bj, jj);
    __set_at(bi, ii, b);
    __set_at(bj, jj, a);
    i = i + 1;
    j = j - 1
  };
  null
};

let contains = lmb (let v, let x) {
  let n = v.size;
  var i = 0;
  while i < n {
    let bi = __at(v.blocks, i / __block);
    if __at(bi, i % __block) == x { return 1 };
    i = i + 1
  };
  0
};

let index_of = lmb (let v, let x) {
  let n = v.size;
  var i = 0;
  while i < n {
    let bi = __at(v.blocks, i / __block);
    if __at(bi, i % __block) == x { return i };
    i = i + 1
  };
  -1
};

let count = lmb (let v, let x) {
  let n = v.size;
  var i = 0;
  var c = 0;
  while i < n {
    let bi = __at(v.blocks, i / __block);
    if __at(bi, i % __block) == x { c = c + 1 };
    i = i + 1
  };
  c
};

let remove_at = lmb (let v, let i) {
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

let swap = lmb (let v, let i, let j) {
  let n = v.size;
  if i < 0 or i >= n or j < 0 or j >= n { panic("vec: index out of range") };
  let a = get(v, i);
  let b = get(v, j);
  set(v, i, b);
  set(v, j, a);
  null
};

let last_index_of = lmb (let v, let x) {
  var i = v.size - 1;
  while i >= 0 {
    let bi = __at(v.blocks, i / __block);
    if __at(bi, i % __block) == x { return i };
    i = i - 1
  };
  -1
};

let insert_at = lmb (let v, let i, let x) {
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

let sort = lmb (let v) {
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

let fill = lmb (let v, let x) {
  let n = v.size;
  var i = 0;
  while i < n {
    set(v, i, x);
    i = i + 1
  };
  null
};

let resize = lmb (let v, let n, let x) {
  if n < 0 { panic("vec: negative size") };
  while v.size > n { pop(v) };
  while v.size < n { push(v, x) };
  null
};

let sorted = lmb (let v) {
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

let first = lmb (let v) {
  if v.size == 0 { panic("vec: empty") };
  get(v, 0)
};

let last = lmb (let v) {
  if v.size == 0 { panic("vec: empty") };
  get(v, v.size - 1)
};

let min = lmb (let v) {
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

let max = lmb (let v) {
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

let slice = lmb (let v, let from, let to) {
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

let sum = lmb (let v) {
  if v.size == 0 { return 0 };
  var total = get(v, 0);
  var i = 1;
  while i < v.size {
    total = total + get(v, i);
    i = i + 1
  };
  total
};

let clone = lmb (let v) {
  let out = new();
  let n = v.size;
  var i = 0;
  while i < n {
    push(out, get(v, i));
    i = i + 1
  };
  out
};

let concat = lmb (let v, let other) {
  let out = clone(v);
  let n = other.size;
  var i = 0;
  while i < n {
    push(out, get(other, i));
    i = i + 1
  };
  out
};

let find_opt = lmb (let v, let x) {
  let n = v.size;
  var i = 0;
  while i < n {
    let cur = get(v, i);
    if cur == x { return record[has: 1, value: cur] };
    i = i + 1
  };
  record[has: 0]
};

let find_last_opt = lmb (let v, let x) {
  var i = v.size - 1;
  while i >= 0 {
    let cur = get(v, i);
    if cur == x { return record[has: 1, value: cur] };
    i = i - 1
  };
  record[has: 0]
};

let product = lmb (let v) {
  if v.size == 0 { return 1 };
  var total = get(v, 0);
  var i = 1;
  while i < v.size {
    total = total * get(v, i);
    i = i + 1
  };
  total
};

let unique = lmb (let v) {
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
