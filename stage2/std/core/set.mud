;; std/core/set.mud — 字符串集合（map<str, int> 薄封装，插入序）。
let map = import("std/core/map");

let new = lmb ()<map<str, int>> {
  map.new()
};

let add = lmb (let s<map<str, int>>, let x<str>)<int> {
  map.put_if_absent(s, x, 1)
};

let has = lmb (let s<map<str, int>>, let x<str>)<int> {
  map.has(s, x)
};

let remove = lmb (let s<map<str, int>>, let x<str>)<int> {
  if map.has(s, x) == 0 { 0 } else {
    map.remove(s, x);
    1
  }
};

let len = lmb (let s<map<str, int>>)<int> {
  map.len(s)
};

let is_empty = lmb (let s<map<str, int>>)<int> {
  map.is_empty(s)
};

let keys = lmb (let s<map<str, int>>)<arr<str>> {
  map.keys(s)
};

let clear = lmb (let s<map<str, int>>)<null> {
  map.clear(s)
};

let clone = lmb (let s<map<str, int>>)<map<str, int>> {
  map.clone(s)
};

let from_arr = lmb (let xs<arr<str>>)<map<str, int>> {
  let s = new();
  for let x in xs {
    add(s, x)
  };
  s
};

let union = lmb (let a<map<str, int>>, let b<map<str, int>>)<map<str, int>> {
  let out = clone(a);
  for let k in b {
    map.put(out, k, 1)
  };
  out
};

let intersect = lmb (let a<map<str, int>>, let b<map<str, int>>)<map<str, int>> {
  let out = new();
  for let k in a {
    if has(b, k) == 1 { map.put(out, k, 1) }
  };
  out
};

let difference = lmb (let a<map<str, int>>, let b<map<str, int>>)<map<str, int>> {
  let out = new();
  for let k in a {
    if has(b, k) == 0 { map.put(out, k, 1) }
  };
  out
};

export new, add, has, remove, len, is_empty, keys, clear, clone,
       from_arr, union, intersect, difference;
