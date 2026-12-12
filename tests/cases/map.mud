;; map.mud — std/core/map：字符串键映射库（两个定长数组 + 线性查找）。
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
  say(map.get(m, "k9"))
};

export main;