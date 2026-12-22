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

export new, add, has, remove, len, is_empty, keys, clear, clone;
