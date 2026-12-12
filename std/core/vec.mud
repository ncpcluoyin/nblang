;; std/core/vec.mud — 可增长数组（spec/02-builtins.md §3.2、§4）
;;
;; 职责：用 record 包一层 + 定长数组 + 手写扩容，提供 new/push/pop/get/set/
;;       len/to_array。全部是 nblang 代码。
;; 依赖：std/core/array（filled/len/at/set_at/slice）、runtime 的 nb_panic
;;       （本地私有绑定，不 import io，避免 io -> vec 与 vec -> io 成环）。
;; 对应规范：02 §3.2 "容器库必须提供的名字"的 std/core/vec 行。
;;
;; 为什么是库不是原语：可增长数组是 C++ 的 std::vector，C 没有对应物；
;; 02 §4 明确它必须写成库，写不出来才说明语言缺能力。

let array = import("std/core/array");

;; 私有 panic：vec 不 import io（io 反过来要 import vec），所以本地绑一个
;; 不导出的 nb_panic。与 string.mud 同一处理，理由见该文件头。
let panic = c_bind_func("nb_panic", [str], none);

;; 空向量：data 是容量为 0 的定长数组，size 是已用长度。
let new = lmb () {
  record[ data: [], size: 0 ]
};

;; 扩容：容量按 2*旧容量+1 增长（空时给 1），把旧元素逐个搬过去。
let __grow = lmb (let v) {
  let old_cap = array.len(v.data);
  let bigger = array.filled((old_cap * 2) + 1, null);
  var i = 0;
  while i < old_cap {
    array.set_at(bigger, i, array.at(v.data, i));
    i = i + 1
  };
  v.data = bigger
};

;; 追加：满了先扩容，再写 size 位置并递增。
let push = lmb (let v, let x) {
  if v.size == array.len(v.data) { __grow(v) };
  array.set_at(v.data, v.size, x);
  v.size = v.size + 1
};

;; 弹出最后一个元素；空向量 panic（02 §3.2 的语义要求）。
let pop = lmb (let v) {
  if v.size == 0 { panic("pop: empty vector") };
  v.size = v.size - 1;
  array.at(v.data, v.size)
};

;; 读：只允许 [0, size)，容量之外的格子属于内部垃圾，不能暴露。
let get = lmb (let v, let i) {
  if i < 0 or i >= v.size { panic("vec.get: index out of range") };
  array.at(v.data, i)
};

;; 写：同样只允许 [0, size)，不通过 set 往尾部塞元素（那是 push 的活）。
let set = lmb (let v, let i, let x) {
  if i < 0 or i >= v.size { panic("vec.set: index out of range") };
  array.set_at(v.data, i, x)
};

let len = lmb (let v) {
  v.size
};

;; 截到当前长度：返回新数组，这样 string.join(vec.to_array(v), "") 就能用，
;; 用户不必去摸 v.data 这种内部字段（02 §3.2 明文要求）。
let to_array = lmb (let v) {
  array.slice(v.data, 0, v.size)
};

export new, push, pop, get, set, len, to_array;