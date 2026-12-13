;; 运行期 panic：record.has_field 的键不是 str（01 §9.5 的第二处例外）。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.has_field(record[ x: 1 ], 0))
};

export main;