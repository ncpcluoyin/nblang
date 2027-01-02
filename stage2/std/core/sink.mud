;; std/core/sink.mud — `<|` 容器写入 / Sink 约定与统一辅助函数（v4）
;;
;; `Sink<Item>` 与 `Source<Item>` trait 统一由 `std/core/traits.mud` 定义并导出。
;; `io.Stream` 已在 `std/core/io.mud` 中通过纯 `record + trait + impl` 实现
;; `Sink<str>`，直接走标准 trait 静态派发（编译器无 `io.Stream` 内置特判）。
;;
;; 自定义类型只需声明并实现 `Sink` trait 的 `push: fn(Self, Item) -> Self`：
;;   let Sink<Item> = trait[ push: fn(Self, Item) -> Self ];
;;   let Sink<MyBuf, int> = impl[ push: lmb (self, x<int>)<MyBuf> { ... } ];
;;   buf <| 1 <| 2;
;;
;; 仍保留编译器内置快速路径的容器类型：
;;   - `vec<T>`            ：追加元素（内联 `nb_vec_push`）
;;   - `map<T, int>` (set) ：加入集合（`set.add` / `map.put_if_absent`）
;;   - `Flow<Ctx, E>`      ：追加步骤（`flow.step`）
;;   - `PureFlow<Ctx>`     ：追加步骤（`flow.pure_step`）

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
  io.write(out, s);
  out
};

export push_vec, push_set, push_stream;
