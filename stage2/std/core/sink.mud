;; std/core/sink.mud — `<|` 容器写入 / Sink 约定与统一辅助函数（v4）
;;
;; 自定义类型只需声明并实现 `Sink` trait 的 `push: fn(Self, Item) -> Self`：
;;   let Sink = trait[ push: fn(Self, int) -> Self ];
;;   let Sink<MyBuf> = record[ push: lmb (self<MyBuf>, x<int>)<MyBuf> { ... } ];
;;   buf <| 1 <| 2;
;;
;; 内置直接支持 `<|` 的类型：
;;   - `vec<T>`            ：追加元素（内联 `nb_vec_push`）
;;   - `map<T, int>` (set) ：加入集合（`set.add` / `map.put_if_absent`）
;;   - `Flow<Ctx, E>`      ：追加步骤（`flow.step`）
;;   - `PureFlow<Ctx>`     ：追加步骤（`flow.pure_step`）
;;   - `io.Stream`         ：写入字符串（`nb_write_fd`）

import [
  "std/core/vec",
  "std/core/set",
  "std/core/io",
];

let push_vec = lmb<T>(let v<vec<T>>, let x<T>)<vec<T>> {
  vec.push(v, x);
  v
};

let push_set = lmb<T>(let s<map<T, int>>, let x<T>)<map<T, int>> {
  set.add(s, x);
  s
};

let push_stream = lmb (let out<record[fd: int]>, let s<str>)<record[fd: int]> {
  io.write_fd(out.fd, s);
  out
};

export push_vec, push_set, push_stream;
