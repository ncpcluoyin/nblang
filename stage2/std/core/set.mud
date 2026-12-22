;; std/core/set.mud — 泛型集合（map<T, int> 薄封装，插入序）。
let map = import("std/core/map");

let new = lmb ()<map<T, int>> {
  map.new()
};

let add = lmb (let s<map<T, int>>, let x<T>)<int> {
  map.put_if_absent(s, x, 1)
};

let has = lmb (let s<map<T, int>>, let x<T>)<int> {
  map.has(s, x)
};

let remove = lmb (let s<map<T, int>>, let x<T>)<int> {
  if map.has(s, x) == 0 { 0 } else {
    map.remove(s, x);
    1
  }
};

let len = lmb (let s<map<T, int>>)<int> {
  map.len(s)
};

let is_empty = lmb (let s<map<T, int>>)<int> {
  map.is_empty(s)
};

let keys = lmb (let s<map<T, int>>)<arr<T>> {
  map.keys(s)
};

let clear = lmb (let s<map<T, int>>)<null> {
  map.clear(s)
};

let clone = lmb (let s<map<T, int>>)<map<T, int>> {
  map.clone(s)
};

let from_arr = lmb (let xs<arr<T>>)<map<T, int>> {
  let s = new();
  for let x in xs {
    add(s, x)
  };
  s
};

let union = lmb (let a<map<T, int>>, let b<map<T, int>>)<map<T, int>> {
  let out = clone(a);
  for let k in b {
    map.put(out, k, 1)
  };
  out
};

let intersect = lmb (let a<map<T, int>>, let b<map<T, int>>)<map<T, int>> {
  let out = new();
  for let k in a {
    if has(b, k) == 1 { map.put(out, k, 1) }
  };
  out
};

let difference = lmb (let a<map<T, int>>, let b<map<T, int>>)<map<T, int>> {
  let out = new();
  for let k in a {
    if has(b, k) == 0 { map.put(out, k, 1) }
  };
  out
};

let is_subset = lmb (let a<map<T, int>>, let b<map<T, int>>)<int> {
  for let k in a {
    if has(b, k) == 0 { return 0 }
  };
  1
};

let is_superset = lmb (let a<map<T, int>>, let b<map<T, int>>)<int> {
  is_subset(b, a)
};

let equals = lmb (let a<map<T, int>>, let b<map<T, int>>)<int> {
  if len(a) != len(b) { return 0 };
  is_subset(a, b)
};

let filter = lmb (let s<map<T, int>>, let pred<fn(T) -> int>)<map<T, int>> {
  let out = new();
  for let k in s {
    if pred(k) != 0 { map.put(out, k, 1) }
  };
  out
};

let for_each = lmb (let s<map<T, int>>, let f<fn(T) -> null>)<null> {
  for let k in s {
    f(k)
  };
  null
};

export new, add, has, remove, len, is_empty, keys, clear, clone,
       from_arr, union, intersect, difference,
       is_subset, is_superset, equals, filter, for_each, to_array;

let to_array = lmb (let s<map<T, int>>)<arr<T>> {
  keys(s)
};
