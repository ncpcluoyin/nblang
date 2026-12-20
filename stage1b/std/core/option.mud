;; std/core/option.mud — 可空值 Option<T> 运行时表示（v4）
;;
;; 值表示：
;;   some(x) -> record[has: 1, value: x]
;;   none()  -> record[has: 0]
;; 静态类型 Option<T> 由 typechecker/lower 跟踪；本模块只提供动态实现。

let panic = c_bind_func("nb_panic", [value], none);

let some = lmb (let x) {
  record[ has: 1, value: x ]
};

let none = lmb () {
  record[ has: 0 ]
};

let is_some = lmb (let o) {
  o.has
};

let is_none = lmb (let o) {
  1 - o.has
};

let unwrap = lmb (let o) {
  if o.has == 0 { panic("option: unwrap on none") };
  o.value
};

let unwrap_or = lmb (let o, let d) {
  if o.has == 0 { d } else { o.value }
};

let map = lmb (let o, let f) {
  if o.has == 0 { record[has: 0] } else { record[has: 1, value: f(o.value)] }
};

let filter = lmb (let o, let f) {
  if o.has == 0 { record[has: 0] } else {
    if f(o.value) == 0 { record[has: 0] } else { record[has: 1, value: o.value] }
  }
};

let expect = lmb (let o, let msg) {
  if o.has == 0 { panic(msg) };
  o.value
};

let and_then = lmb (let o, let f) {
  if o.has == 0 { record[has: 0] } else { f(o.value) }
};

let or_else = lmb (let o, let f) {
  if o.has == 0 { f() } else { o }
};

let or_with = lmb (let o, let d) {
  if o.has == 0 { d } else { o }
};

let flatten = lmb (let o) {
  if o.has == 0 { record[has: 0] } else { o.value }
};

export some, none, is_some, is_none, unwrap, unwrap_or, unwrap_or_else, map_or, map_or_else, map, filter, expect, and_then, or_else, or_with, xor, flatten, zip, to_array, contains;

let unwrap_or_else = lmb (let o, let f) {
  if o.has == 0 { f() } else { o.value }
};

let map_or = lmb (let o, let d, let f) {
  if o.has == 0 { d } else { f(o.value) }
};

let zip = lmb (let a, let b, let f) {
  if a.has == 0 or b.has == 0 { record[has: 0] } else {
    record[has: 1, value: f(a.value, b.value)]
  }
};

let xor = lmb (let a, let b) {
  if a.has == 0 and b.has == 0 { record[has: 0] } else {
    if a.has != 0 and b.has != 0 { record[has: 0] } else {
      if a.has != 0 { a } else { b }
    }
  }
};

let map_or_else = lmb (let o, let d, let f) {
  if o.has == 0 { d() } else { f(o.value) }
};

let to_array = lmb (let o) {
  if o.has == 0 { [] } else { [o.value] }
};

let contains = lmb (let o, let v) {
  if o.has == 0 { 0 } else {
    if o.value == v { 1 } else { 0 }
  }
};
