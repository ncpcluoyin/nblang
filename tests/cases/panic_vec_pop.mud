;; 运行期 panic：vec.pop 空向量（02 §3.2.1 的库层消息）。
let std = import("prelude");
let vec = import("std/core/vec");
let say = std.say;

let main = lmb () {
  let v = vec.new();
  say(vec.pop(v))
};

export main;