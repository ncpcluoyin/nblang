;; 运行期 panic：record.field 的键不是 str。
;; record 的三个键操作是 01 §9.5 的第二处例外：消息里保留 nb_ 前缀。
let std = import("prelude");
let say = std.say;

let main = lmb () {
  say(std.field(record[ x: 1 ], 0))
};

export main;