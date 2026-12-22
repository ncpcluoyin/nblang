;; std/core/map.mud — 字符串键映射（spec/02-builtins.md §3.2.2、§4）
;;
;; 职责：new/put/get/has/remove/keys/len，**查找均摊 O(1)**（v3.34 硬规定）。
;; 依赖：std/core/array、runtime 的 nb_panic（本地私有绑定，不 import
;;       io，避免 io -> map 成环；理由见 vec.mud 同款）。
;;
;; ── 为什么必须 O(1)（02 §4 的另一面）──────────────────────────────────
;; 编译器自己的符号表就建在 map 上（§4 的自我检验）。线性查找在小表上没
;; 问题，但表一大就是平方级：n=5000 时 n²/2 次字符串比较就是几百毫秒，
;; 直接让编译器"比 CPython 还慢"。v3.34 因此把"线性查找够用"那句撤回，
;; 改成审计复杂度：**查找必须均摊 O(1)**。
;;
;; ── 实现形状（02 §3.2.2 允许实现自由，这里选一种）────────────────────
;;     record[ keys: arr, vals: arr, slots: arr, size: int ]
;;
;; * keys / vals：**定长数组 + 容量翻倍**（不是 vec）。语义上它们按插入序
;;   存前 size 项，`keys()` 返回 `slice(keys, 0, size)`——正好是规范要的
;;   "新数组、插入序、长度 = len"。用 arr 而不是 vec 是为了让热路径全走
;;   `array.at` / `array.set_at`：这两个已经是 nbrt.h 里的 static inline
;;   （09 §8 v3.33），而 vec 的 get 还要多一层块指针间接 + 自己的越界检查；
;; * slots：容量为 2 的幂的定长数组，每格存"该键在 keys 里的下标"，-1 表示
;;   空槽。开放寻址 + 线性探测，负载因子 ≤ 1/2，所以查找失败时遇到空槽就能
;;   停（**不设墓碑**：remove 直接整表重建，见下）；
;; * size：元素个数。
;;
;; **小表快路径**（性能，不改变复杂度）：size <= 8 时直接线性比键——常数个
;; 比较比"算哈希 + 探测 + 一次比较"更快，而 8 是常数，所以渐近仍是 O(1)；
;; size 一旦超过 8 就走哈希表，**大表永远不会退化成线性**（02 §3.2.2 要防的
;; 是几千条目时的平方级，不是小表的常数因子）。slots 只在 size > 8 时维护，
;; 第 9 个键插入时整表建一次。
;;
;; 哈希是 FNV-1a 的 32 位常数版（offset 2166136261、prime 16777619），在
;; int64 上自然回绕；取槽位时 `h & (cap - 1)`——cap 是 2 的幂，这就是取模，
;; 且负数按二补数取低位后非负（01 §7.1）。
;;
;; ── 语义里两条容易写错的 ──────────────────────────────────────────────
;; 1. **插入序与哈希无关**（02 §3.2.2）：哈希只决定查找路径，`keys()` 永远
;;    走 keys 数组的前 size 项；覆盖已有键只换值、不动位置。
;; 2. **remove 不能交换删除**：其余键的相对顺序必须不变，所以做"左移覆盖 +
;;    size 减一 + 重建 slots"（O(n)，但 remove 不是热路径；get 的 O(1) 不受
;;    影响）。不重建的话，被删位置之后的下标全错一位。
;;
;; ── 键类型 ────────────────────────────────────────────────────────────
;; 规范只收 str（02 §3.2.2），且"传别的类型时库不做额外检查"——== 会按
;; 01 §6 决定（引用类型 panic、混搭给 0）。但哈希需要读字节，所以这里保留
;; 一个 type_of 判断：非 str 键走**线性比较**的慢路径，语义仍由 == 决定，
;; 只是不参与哈希表。正常用法（str 键）全部走 O(1)，这条判断的开销是每个
;; 操作一次 C 调用，相对一次字符串比较可以忽略。

let array = import("std/core/array");

;; 私有 panic：理由同 vec.mud（map 不 import io，避免 io -> map 成环）。
let panic = c_bind_func("nb_panic", [value], none);

;; 初始槽数（2 的幂）与初始键容量。
let __initial_slots = 8;
let __initial_keys  = 8;

;; 小表阈值：size <= 这个值走线性比较（见文件头"小表快路径"）。
let __small = 8;

;; FNV-1a 的 32 位常数；用 int64 累积、自然回绕。
let __fnv_offset = 2166136261;
let __fnv_prime  = 16777619;

;; 空槽标记。
let __empty = 0 - 1;

;; 新建空槽数组：cap 格、全是 -1。
let __make_slots = lmb (let cap<int>)<arr<int>> {
  array.filled(cap, __empty)
};

;; str 的哈希值。遍历字节（array.at 对 str 给 0..255），int64 回绕。
let __hash_str = lmb (let s<str>)<int> {
  var h = __fnv_offset;
  let n = array.len(s);
  var i = 0;
  while i < n {
    h = h ^ array.at(s, i);
    h = h * __fnv_prime;
    i = i + 1
  };
  h
};

;; 空映射：三个定长数组 + size。keys/vals 先给 0 长度，第一次 put 再扩。
let new = lmb ()<map<K,T>> {
  record[ keys: array.filled(0, null), vals: array.filled(0, null),
          slots: __make_slots(__initial_slots), size: 0 ]
};

;; 把 keys[pos] 放进它的哈希槽（调用前该键必须还没有位置）。
;; 非 str 键不进哈希表（慢路径按线性扫，见 __find）；这只会让表"装得比
;; size 松"，不影响 str 键的探测终止条件。
let __insert_pos = lmb (let m<map<K,T>>, let pos<int>)<null> {
  let keys = m.keys;
  let slots = m.slots;
  let key = array.at(keys, pos);
  if __is_str(key) == 0 and __is_int(key) == 0 { return null };
  let cap = array.len(slots);
  let mask = cap - 1;
  var i = __hash_key(key) & mask;
  while array.at(slots, i) >= 0 {
    i = (i + 1) & mask
  };
  array.set_at(slots, i, pos)
};

;; 槽扩容：容量翻倍、重建（只重排哈希，不动 keys 顺序）。
let __grow_slots = lmb (let m<map<K,T>>)<null> {
  let cap = array.len(m.slots) * 2;
  m.slots = __make_slots(cap);
  var pos = 0;
  while pos < m.size {
    __insert_pos(m, pos);
    pos = pos + 1
  }
};

;; 键/值数组扩容：容量翻倍（array.grow 语义是纯函数，前缀照抄、其余 null）。
let __grow_keys = lmb (let m<map<K,T>>)<null> {
  let cap = array.len(m.keys);
  let next = if cap == 0 { __initial_keys } else { cap * 2 };
  m.keys = array.grow(m.keys, next);
  m.vals = array.grow(m.vals, next)
};

;; 按当前 keys 重建 slots（remove 用；顺序不变，只修下标）。
let __rebuild = lmb (let m<map<K,T>>)<null> {
  m.slots = __make_slots(array.len(m.slots));
  var pos = 0;
  while pos < m.size {
    __insert_pos(m, pos);
    pos = pos + 1
  }
};

;; 找键：命中给 keys 里的下标，未命中给 -1。
;;   * str：哈希探测，遇到空槽即停（没有墓碑，见文件头）；
;;   * 其它：线性扫（规范不检查键类型，语义交给 ==）。
;; 线性比较（小表快路径 / 非 str 键的慢路径）。
let __find_linear = lmb (let m<map<K,T>>, let k<K>)<int> {
  let keys = m.keys;
  let n = m.size;
  var pos = 0;
  while pos < n {
    if array.at(keys, pos) == k { return pos };
    pos = pos + 1
  };
  -1
};

let __find = lmb (let m<map<K,T>>, let k<K>)<int> {
  if m.size <= __small { return __find_linear(m, k) };
  if __is_str(k) == 0 and __is_int(k) == 0 { return __find_linear(m, k) };
  let slots = m.slots;
  let keys = m.keys;
  let cap = array.len(slots);
  let mask = cap - 1;
  var i = __hash_key(k) & mask;
  var steps = 0;
  while steps < cap {
    let pos = array.at(slots, i);
    if pos < 0 { return -1 };
    if array.at(keys, pos) == k { return pos };
    i = (i + 1) & mask;
    steps = steps + 1
  };
  -1
};

;; 取：不存在给 null（02 §3.2.2：与"存在但值是 null"不区分）。
let get = lmb (let m<map<K,T>>, let k<K>)<T> {
  let pos = __find(m, k);
  if pos < 0 { return null };
  array.at(m.vals, pos)
};

;; 放：键已存在只换值、位置不变；不存在则追加到插入序尾部（必要时先扩容）。
let get_opt = lmb (let m<map<K,T>>, let k<K>)<Option<T>> {
  let pos = __find(m, k);
  if pos < 0 { record[has: 0] } else { record[has: 1, value: array.at(m.vals, pos)] }
};

let put = lmb (let m<map<K,T>>, let k<K>, let v<T>)<null> {
  let pos = __find(m, k);
  if pos >= 0 {
    return array.set_at(m.vals, pos, v)
  };
  var size = m.size;
  var karr = m.keys;
  var varr = m.vals;
  if size == array.len(karr) {
    __grow_keys(m);
    karr = m.keys;
    varr = m.vals
  };
  array.set_at(karr, size, k);
  array.set_at(varr, size, v);
  size = size + 1;
  m.size = size;
  if size > __small {
    ;; 进入/维持哈希表。第 9 个键（或 remove 后又涨回来）必须整表重建，
    ;; 因为小表阶段 slots 是空的/过期的。
    if size == __small + 1 or size * 2 > array.len(m.slots) {
      __grow_slots(m)
    } else {
      __insert_pos(m, size - 1)
    }
  }
};

;; 有没有这个键：0/1（存在但值是 null 也要给 1，所以不能用 get）。
let has = lmb (let m<map<K,T>>, let k<K>)<int> {
  if __find(m, k) >= 0 { 1 } else { 0 }
};

;; 删：存在则删除且**其余键相对顺序不变**；不存在什么都不做。
;; 做法：keys/vals 从被删位置左移覆盖，size 减一，重建 slots。
let remove = lmb (let m<map<K,T>>, let k<K>)<null> {
  let pos = __find(m, k);
  if pos < 0 { return null };
  let keys = m.keys;
  let vals = m.vals;
  var size = m.size;
  var i = pos;
  while i < size - 1 {
    array.set_at(keys, i, array.at(keys, i + 1));
    array.set_at(vals, i, array.at(vals, i + 1));
    i = i + 1
  };
  size = size - 1;
  m.size = size;
  if size > __small { __rebuild(m) };
  null
};

;; 键数组：当前插入序的新数组（长度 = len；改它不影响 map 自己）。
let keys = lmb (let m<map<K,T>>)<arr<K>> {
  array.slice(m.keys, 0, m.size)
};

;; 元素个数。
let len = lmb (let m<map<K,T>>)<int> {
  m.size
};

;; 删并返回被删值：不存在 none，存在 some(旧值)。
let remove_opt = lmb (let m<map<K,T>>, let k<K>)<Option<T>> {
  let pos = __find(m, k);
  if pos < 0 { record[has: 0] } else {
    let keys = m.keys;
    let vals = m.vals;
    let old = array.at(vals, pos);
    var size = m.size;
    var i = pos;
    while i < size - 1 {
      array.set_at(keys, i, array.at(keys, i + 1));
      array.set_at(vals, i, array.at(vals, i + 1));
      i = i + 1
    };
    size = size - 1;
    m.size = size;
    if size > __small { __rebuild(m) };
    record[has: 1, value: old]
  }
};

export new, from_arrays, put, put_if_absent, get, get_opt, get_or, has, remove, remove_opt, keys, values, len, is_empty, clear, clone, extend, map_values, filter_keys, for_each;

let __is_str = c_bind_func("nb_is_str", [value], value);

let get_or = lmb (let m<map<K,T>>, let k<K>, let d<T>)<T> {
  let pos = __find(m, k);
  if pos < 0 { d } else { array.at(m.vals, pos) }
};

let is_empty = lmb (let m<map<K,T>>)<int> {
  if m.size == 0 { 1 } else { 0 }
};

let clear = lmb (let m<map<K,T>>)<null> {
  m.size = 0;
  null
};

let values = lmb (let m<map<K,T>>)<arr<T>> {
  array.slice(m.vals, 0, m.size)
};

let extend = lmb (let m<map<K,T>>, let other<map<K,T>>)<null> {
  let ks = keys(other);
  var i = 0;
  while i < array.len(ks) {
    let k = array.at(ks, i);
    let pos = __find(other, k);
    if pos >= 0 { put(m, k, array.at(other.vals, pos)) };
    i = i + 1
  };
  null
};

let put_if_absent = lmb (let m<map<K,T>>, let k<K>, let v<T>)<int> {
  let pos = __find(m, k);
  if pos < 0 {
    put(m, k, v);
    1
  } else {
    0
  }
};

let clone = lmb (let m<map<K,T>>)<map<K,T>> {
  let out = new();
  let ks = keys(m);
  var i = 0;
  while i < array.len(ks) {
    let k = array.at(ks, i);
    let pos = __find(m, k);
    put(out, k, array.at(m.vals, pos));
    i = i + 1
  };
  out
};

let __is_int = c_bind_func("nb_is_int", [value], value);

let __hash_key = lmb (let k<K>)<int> {
  if __is_int(k) == 1 {
    let x<int> = k<int>;
    let h = x * 2654435761;
    h
  } else {
    __hash_str(k<str>)
  }
};

let map_values = lmb (let m<map<K,T>>, let f<fn(T) -> U>)<map<K,U>> {
  let out<map<K,U>> = new();
  let ks = keys(m);
  var i = 0;
  while i < array.len(ks) {
    let k = array.at(ks, i);
    put(out, k, f(get(m, k)));
    i = i + 1
  };
  out
};

let filter_keys = lmb (let m<map<K,T>>, let pred<fn(K) -> int>)<map<K,T>> {
  let out<map<K,T>> = new();
  let ks = keys(m);
  var i = 0;
  while i < array.len(ks) {
    let k = array.at(ks, i);
    if pred(k) != 0 { put(out, k, get(m, k)) };
    i = i + 1
  };
  out
};

let for_each = lmb (let m<map<K,T>>, let f<fn(K, T) -> null>)<null> {
  let ks = keys(m);
  var i = 0;
  while i < array.len(ks) {
    let k = array.at(ks, i);
    f(k, get(m, k));
    i = i + 1
  };
  null
};

let from_arrays = lmb (let ks<arr<K>>, let vs<arr<T>>)<map<K,T>> {
  if array.len(ks) != array.len(vs) { panic("map: keys/vals length mismatch") };
  let out<map<K,T>> = new();
  var i = 0;
  while i < array.len(ks) {
    put(out, array.at(ks, i), array.at(vs, i));
    i = i + 1
  };
  out
};
