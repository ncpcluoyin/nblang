;; std/core/wire.mud — 强类型内存 FIFO 环形缓冲流 `Wire<T>`（同时实现 Source<T> 与 Sink<T>）
;;
;; 基于环形缓冲 `buf: arr<T>` + `head` + `len` 实现：
;;   - 入队满时自动 2 倍扩容；
;;   - 出队时立即将旧槽位清为 `null`，断开引用让 GC 及时回收已消费对象；
;;   - 内存上界严格等于峰值积压量，而非历史写入总量。
;;
;; 用法：
;;   let w<wire<str>> = wire.new();
;;   w <| "a" <| "b";
;;   let first<Option<str>> = wire.next(w);

import [
  "std/core/option",
];

let __filled   = c_bind_func("nb_filled",    [value, value], value);
let __at       = c_bind_func("nb_at",        [value, value], value);
let __set_at   = c_bind_func("nb_set_at",    [value, value, value], none);
let __len      = c_bind_func("nb_len",       [value], value);
let __wire_push = c_bind_func("nb_wire_push", [value, value], none);
let __wire_pop  = c_bind_func("nb_wire_pop",  [value], value);

let Source<Item> = trait[
  next: fn(Self)<Option<Item>>,
];

let Sink<Item> = trait[
  push: fn(Self, Item)<Self>,
];

let Wire<T><type> = record[
  buf: arr<T>,
  head: int,
  len: int,
];

let new = lmb<T>()<Wire<T>> {
  record[ buf: __filled(8, null), head: 0, len: 0 ]
};

let push = lmb<T>(let w<Wire<T>>, let item<T>)<Wire<T>> {
  __wire_push(w, item);
  w
};

let next = lmb<T>(let w<Wire<T>>)<Option<T>> {
  if w.len == 0 {
    return option.none<T>()
  };
  option.some<T>(__wire_pop(w))
};

let len = lmb<T>(let w<Wire<T>>)<int> {
  w.len
};

let is_empty = lmb<T>(let w<Wire<T>>)<int> {
  if w.len == 0 { 1 } else { 0 }
};

let to_array = lmb<T>(let w<Wire<T>>)<arr<T>> {
  let n = w.len;
  if n == 0 { return [] };
  let cap = __len(w.buf);
  let out = __filled(n, null);
  var i = 0;
  var idx = w.head;
  while i < n {
    __set_at(out, i, __at(w.buf, idx));
    idx = idx + 1;
    if idx >= cap { idx = 0 };
    i = i + 1
  };
  out
};

let Source<Wire<T>, T> = impl[
  next: lmb (self)<Option<T>> {
    if self.len == 0 {
      return option.none<T>()
    };
    option.some<T>(__wire_pop(self))
  },
];

let Sink<Wire<T>, T> = impl[
  push: lmb (self, item<T>)<Wire<T>> {
    __wire_push(self, item);
    self
  },
];

export Source, Sink, Wire, new, push, next, len, is_empty, to_array;
