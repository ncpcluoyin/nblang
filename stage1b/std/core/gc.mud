;; std/core/gc.mud — 保守标记-清除 GC 的薄绑定
let enable  = c_bind_func("nb_gc_enable", [], none);
let limit   = c_bind_func("nb_gc_limit", [int], none);
let collect = c_bind_func("nb_gc_collect", [], int);
let on      = c_bind_func("nb_gc_on", [], int);
let live    = c_bind_func("nb_gc_live_bytes", [], int);
let count   = c_bind_func("nb_gc_collections", [], int);
export enable, limit, collect, on, live, count;
