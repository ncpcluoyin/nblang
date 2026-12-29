;; std/core/wire.mud — 强类型内存 FIFO 流 `Wire<T>`（同时实现 Source<T> 与 Sink<T>）
;;
;; 基于 `vec<T>` + 读游标 `head` 实现，零特判、显式初始化：
;;   let w<Wire<str>> = wire.new();
;;   w <| "a" <| "b";
;;   let first<Option<str>> = wire.next(w);

import [
  "std/core/vec",
  "std/core/option",
];

let Source<Item> = trait[
  next: fn(Self)<Option<Item>>,
];

let Sink<Item> = trait[
  push: fn(Self, Item)<Self>,
];

let Wire<T><type> = record[
  data: vec<T>,
  head: int,
];

let new = lmb<T>()<Wire<T>> {
  let d<vec<T>> = vec.new();
  record[ data: d, head: 0 ]
};

let push = lmb<T>(let w<Wire<T>>, let item<T>)<Wire<T>> {
  vec.push(w.data, item);
  w
};

let next = lmb<T>(let w<Wire<T>>)<Option<T>> {
  if w.head >= vec.len(w.data) {
    return option.none<T>()
  };
  let v = vec.get(w.data, w.head);
  w.head = w.head + 1;
  option.some<T>(v)
};

let len = lmb<T>(let w<Wire<T>>)<int> {
  let rem = vec.len(w.data) - w.head;
  if rem < 0 { 0 } else { rem }
};

let is_empty = lmb<T>(let w<Wire<T>>)<int> {
  if w.head >= vec.len(w.data) { 1 } else { 0 }
};

let to_array = lmb<T>(let w<Wire<T>>)<arr<T>> {
  let out<vec<T>> = vec.new();
  var i = w.head;
  let n = vec.len(w.data);
  while i < n {
    vec.push(out, vec.get(w.data, i));
    i = i + 1
  };
  vec.to_array(out)
};

let Source<Wire<T>, T> = impl[
  next: lmb (self)<Option<T>> {
    if self.head >= vec.len(self.data) {
      return option.none<T>()
    };
    let v = vec.get(self.data, self.head);
    self.head = self.head + 1;
    option.some<T>(v)
  },
];

let Sink<Wire<T>, T> = impl[
  push: lmb (self, item<T>)<Wire<T>> {
    vec.push(self.data, item);
    self
  },
];

export Source, Sink, Wire, new, push, next, len, is_empty, to_array;
