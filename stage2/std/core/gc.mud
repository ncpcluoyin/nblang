;; std/core/gc.mud — 保守标记-清除 GC 的薄绑定
let enable<fn() -> null>  = c_bind_func("nb_gc_enable", [], none);
let limit<fn(int) -> null>   = c_bind_func("nb_gc_limit", [int], none);
let collect<fn() -> int> = c_bind_func("nb_gc_collect", [], int);
let on<fn() -> int>      = c_bind_func("nb_gc_on", [], int);
let live<fn() -> int>    = c_bind_func("nb_gc_live_bytes", [], int);
let count<fn() -> int>   = c_bind_func("nb_gc_collections", [], int);
let disable = lmb ()<null> { limit(0) };
export enable, disable, limit, collect, on, live, count;
