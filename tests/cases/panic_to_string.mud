;; 运行期 panic：to_string 只收 int/float/str/null，数组不行。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say([1, 2])
};

export main;