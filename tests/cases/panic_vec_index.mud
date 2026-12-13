;; 运行期 panic：vec.get 越界（02 §3.2.1 的库层消息）。
let std = import("prelude");
let vec = import("std/core/vec");
let say = std.say;

let main = lmb () {
  let v = vec.new();
  vec.push(v, 1);
  say(vec.get(v, 1))
};

export main;