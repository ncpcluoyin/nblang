;; vec_chunks.mud — 分块 vec：跨块 push、reserve、字段形状与 to_array。
let std = import("prelude");
let vec = import("std/core/vec");
let say = std.say;
let format = std.format;

let main = lmb () {
  let v = vec.new();
  ;; 字段集是规范的一部分：keys 必须是 blocks / size（插入序）
  say(std.join(std.keys(v), " "));

  ;; reserve 之后 push 100 个，跨过 3 个块边界
  vec.reserve(v, 100);
  var i = 0;
  while i < 100 {
    vec.push(v, i);
    i = i + 1
  };
  say(format("{} {} {}", [vec.len(v), vec.get(v, 0), vec.get(v, 99)]));

  ;; pop 不影响高水位（blocks 长度），逻辑长度减一
  say(format("{} {}", [vec.pop(v), vec.len(v)]));

  vec.set(v, 5, 500);
  say(format("{}", [vec.get(v, 5)]));

  let arr = vec.to_array(v);
  say(format("{} {} {}", [std.len(arr), std.at(arr, 0), std.at(arr, 98)]))
};

export main;
