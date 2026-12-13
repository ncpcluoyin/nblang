;; std/core/map.mud — 动态键映射（spec/02-builtins.md §3.2、§4）
;;
;; 职责：两个定长数组（keys / vals）+ size + 线性查找，提供 new/put/get/
;;       has/remove/keys/len。全部是 nblang 代码，插入序保持稳定。
;; 依赖：std/core/array、runtime 的 nb_panic（本地私有绑定，见 vec.mud 同款
;;       理由：map 不 import io，避免成环）。
;; 对应规范：02 §3.2 的 std/core/map 行 + §3.2.2 的行为表（v3.29 写死）。
;;
;; 为什么是库不是原语：哈希表是 C++ 的 std::unordered_map，C 没有对应物，
;; 02 §4 规定必须写成库。这里用线性查找而不是哈希：编译器规模的符号表足够，
;; 且先把语言表达能力压一遍（02 §4 的自我检验）。
;;
;; 键的类型：约定为 str（== 对 str 按字节比较，合法）；传 arr/rec 作键会
;; 在 == 处按 01 §6 panic "use is"，这是使用错误而不是库的隐含语义。

let array = import("std/core/array");

;; 私有 panic：理由同 vec.mud。
let panic = c_bind_func("nb_panic", [value], none);

;; 空映射：keys/vals 是容量 0 的定长数组，size 是已用长度。
let new = lmb () {
  record[ keys: [], vals: [], size: 0 ]
};

;; 扩容：容量 2*旧容量+1，两列同步搬。
let __grow = lmb (let m) {
  let old_cap = array.len(m.keys);
  let bigger_keys = array.filled((old_cap * 2) + 1, null);
  let bigger_vals = array.filled((old_cap * 2) + 1, null);
  var i = 0;
  while i < old_cap {
    array.set_at(bigger_keys, i, array.at(m.keys, i));
    array.set_at(bigger_vals, i, array.at(m.vals, i));
    i = i + 1
  };
  m.keys = bigger_keys;
  m.vals = bigger_vals
};

;; 线性查找：命中给下标，未命中给 -1。插入序 = 下标序。
let __find = lmb (let m, let k) {
  var i = 0;
  while i < m.size {
    if array.at(m.keys, i) == k { return i };
    i = i + 1
  };
  -1
};

;; 取：不存在给 null（02 §3.2 的语义；与"存在但值为 null"不做区分）。
let get = lmb (let m, let k) {
  let i = __find(m, k);
  if i < 0 { null } else { array.at(m.vals, i) }
};

;; 放：键已存在就覆盖，否则追加到尾部（满时先扩容）。
let put = lmb (let m, let k, let v) {
  let i = __find(m, k);
  if i >= 0 {
    array.set_at(m.vals, i, v)
  } else {
    if m.size == array.len(m.keys) { __grow(m) };
    array.set_at(m.keys, m.size, k);
    array.set_at(m.vals, m.size, v);
    m.size = m.size + 1
  }
};

;; 有没有这个键：0/1。
let has = lmb (let m, let k) {
  __find(m, k) >= 0
};

;; 删：找到后左移覆盖，size 减一，尾格清成 null（避免留下引用）。
;; 返回 null；02 §3.2 没有规定 remove 的返回值，这里不做额外语义。
let remove = lmb (let m, let k) {
  let i = __find(m, k);
  if i < 0 { return null };
  var j = i;
  while j < m.size - 1 {
    array.set_at(m.keys, j, array.at(m.keys, j + 1));
    array.set_at(m.vals, j, array.at(m.vals, j + 1));
    j = j + 1
  };
  m.size = m.size - 1;
  array.set_at(m.keys, m.size, null);
  array.set_at(m.vals, m.size, null);
  null
};

;; 键数组：已用部分的前缀切片，插入序（新数组，不暴露内部容量）。
let keys = lmb (let m) {
  array.slice(m.keys, 0, m.size)
};

let len = lmb (let m) {
  m.size
};

export new, put, get, has, remove, keys, len;
