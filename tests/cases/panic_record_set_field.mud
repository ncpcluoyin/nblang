;; 运行期 panic：record.set_field 的键不是 str（01 §9.5 的第二处例外）。
let std = import("prelude");

let main = lmb () {
  std.set_field(record[ x: 1 ], 0, 2)
};

export main;