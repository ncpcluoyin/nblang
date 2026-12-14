;; map.mud — std/core/map：字符串键映射库（哈希 + 插入序，查找均摊 O(1)；
;; 02 §3.2.2 v3.34）。
let std = import("prelude");
let map = import("std/core/map");
let say = std.say;
let format = std.format;
let join = std.join;

let main = lmb () {
  let m = map.new();
  map.put(m, "a", 1);
  map.put(m, "b", 2);
  say(format("{} {}", [map.get(m, "a"), map.get(m, "b")]));
  say(format("{} {}", [map.has(m, "a"), map.has(m, "zz")]));
  say(map.get(m, "zz") is null);
  ;; 覆盖已有键：不新增
  map.put(m, "a", 3);
  say(format("{} {}", [map.len(m), map.get(m, "a")]));
  ;; 扩容路径
  var i = 0;
  while i < 10 {
    map.put(m, std.format("k{}", [i]), i);
    i = i + 1
  };
  say(map.len(m));
  say(join(map.keys(m), ","));
  say(map.get(m, "k9"));
  ;; remove：删中间键，其余键保持相对顺序（02 §3.2.2）
  map.remove(m, "a");
  say(format("{} {}", [map.len(m), map.has(m, "a")]));
  say(join(map.keys(m), ","));
  ;; keys 返回新数组：改返回值不影响 map 自己
  let ks = map.keys(m);
  std.set_at(ks, 0, "zz");
  say(join(map.keys(m), ","));
  ;; remove 不存在的键：什么都不做
  map.remove(m, "nope");
  say(map.len(m))
};

export main;
