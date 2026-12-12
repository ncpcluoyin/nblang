;; 运行期 panic：slice 越界。
let std = import("prelude");
let say = std.say;
let slice = std.slice;

let main = lmb () {
  say(slice([1, 2], 0, 5))
};

export main;