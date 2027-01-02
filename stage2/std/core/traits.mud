;; std/core/traits.mud — 核心公共 trait 约定（零依赖）
;;
;; 统一定义并导出 Sink<Item> 与 Source<Item>，供 std/core/io、
;; std/core/source、std/core/sink、std/core/wire 及用户代码共同引用，
;; 避免在多个模块中重复声明同名 trait。

let Sink<Item> = trait[
  push: fn(Self, Item)<Self>,
];

let Source<Item> = trait[
  next: fn(Self)<Option<Item>>,
];

export Sink, Source;
