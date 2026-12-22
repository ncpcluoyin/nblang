;; std/core/option.mud — 可空值 Option<T> 运行时表示（v4）
;;
;; 值表示：
;;   some(x) -> record[has: 1, value: x]
;;   none()  -> record[has: 0]
;; 静态类型 Option<T> 由 typechecker/lower 跟踪；本模块只提供动态实现。

let panic = c_bind_func("nb_panic", [value], none);

let some = lmb (let x<T>)<Option<T>> {
  record[ has: 1, value: x ]
};

let none = lmb ()<Option<T>> {
  record[ has: 0 ]
};

let is_some = lmb (let o<Option<T>>)<int> {
  o.has
};

let is_none = lmb (let o<Option<T>>)<int> {
  1 - o.has
};

let unwrap = lmb (let o<Option<T>>)<T> {
  if o.has == 0 { panic("option: unwrap on none") };
  o.value
};

let unwrap_or = lmb (let o<Option<T>>, let d<T>)<T> {
  if o.has == 0 { d } else { o.value }
};

let map = lmb (let o<Option<T>>, let f<fn(T) -> U>)<Option<U>> {
  if o.has == 0 { record[has: 0] } else { record[has: 1, value: f(o.value)] }
};

let filter = lmb (let o<Option<T>>, let f<fn(T) -> int>)<Option<T>> {
  if o.has == 0 { record[has: 0] } else {
    if f(o.value) == 0 { record[has: 0] } else { record[has: 1, value: o.value] }
  }
};

let expect = lmb (let o<Option<T>>, let msg<str>)<T> {
  if o.has == 0 { panic(msg) };
  o.value
};

let and_then = lmb (let o<Option<T>>, let f<fn(T) -> Option<U>>)<Option<U>> {
  if o.has == 0 { record[has: 0] } else { f(o.value) }
};

let or_else = lmb (let o<Option<T>>, let f<fn() -> Option<T>>)<Option<T>> {
  if o.has == 0 { f() } else { o }
};

let or_with = lmb (let o<Option<T>>, let d<Option<T>>)<Option<T>> {
  if o.has == 0 { d } else { o }
};

let flatten = lmb (let o<Option<Option<T>>>)<Option<T>> {
  if o.has == 0 { record[has: 0] } else { o.value }
};

export some, none, is_some, is_none, unwrap, unwrap_or, unwrap_or_else, map_or, map_or_else, map, filter, expect, and_then, or_else, or_with, xor, flatten, zip, to_array, contains;

let unwrap_or_else = lmb (let o<Option<T>>, let f<fn() -> T>)<T> {
  if o.has == 0 { f() } else { o.value }
};

let map_or = lmb (let o<Option<T>>, let d<U>, let f<fn(T) -> U>)<U> {
  if o.has == 0 { d } else { f(o.value) }
};

let zip = lmb (let a<Option<A>>, let b<Option<B>>, let f<fn(A, B) -> C>)<Option<C>> {
  if a.has == 0 or b.has == 0 { record[has: 0] } else {
    record[has: 1, value: f(a.value, b.value)]
  }
};

let xor = lmb (let a<Option<T>>, let b<Option<T>>)<Option<T>> {
  if a.has == 0 and b.has == 0 { record[has: 0] } else {
    if a.has != 0 and b.has != 0 { record[has: 0] } else {
      if a.has != 0 { a } else { b }
    }
  }
};

let map_or_else = lmb (let o<Option<T>>, let d<fn() -> U>, let f<fn(T) -> U>)<U> {
  if o.has == 0 { d() } else { f(o.value) }
};

let to_array = lmb (let o<Option<T>>)<arr<T>> {
  if o.has == 0 { [] } else { [o.value] }
};

let contains = lmb (let o<Option<T>>, let v<T>)<int> {
  if o.has == 0 { 0 } else {
    if o.value == v { 1 } else { 0 }
  }
};
