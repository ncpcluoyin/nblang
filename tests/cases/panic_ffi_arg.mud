;; 运行期 panic：FFI 实参类型不符（角色是 float，给了 int）。
let std = import("prelude");
let math = import("std/c/math");
let say = std.say;

let main = lmb () {
  say(math.sqrt(1))
};

export main;