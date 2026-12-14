;; format_nested.mud — format 的 scratch 隔离与重入（02 §3.3.1 v3.35）：
;; format 与 to_string 各用一个模块级缓冲；嵌套调用不能互相覆盖。
let std = import("prelude");
let say = std.say;
let format = std.format;
let to_string = std.to_string;

let main = lmb () {
  ;; 共用 scratch 时这里会串成 "2 2" 之类
  say(format("{} {}", [1, 2]));
  ;; 实参里嵌套 to_string
  say(format("{}", [to_string(5)]));
  ;; format 自身重入：内层先求值完，外层缓存不能被子调用覆盖
  say(format("{}-{}-{}", [format("{}", [1]), 2, 3]));
  ;; 转义与外层字面片段混排
  say(format("{{}} {}", [format("{}:{}", [1, 2])]));
  ;; 8 个实参：实参缓存扩容路径
  say(format("{}{}{}{}{}{}{}{}",
             ["a", "b", "c", "d", "e", "f", "g", "h"]));
  ;; 同一个 str 实参重复用
  let x = "xy";
  say(format("{}|{}|{}", [x, x, x]));
  ;; 连续 to_string 与 format 交错：scratch 被后续调用反复覆盖，
  ;; 已返回的 str 必须是**拷贝**，不能被后来的转换改掉
  let s1 = to_string(11);
  let f1 = format("{}", [22]);
  let s2 = to_string(33);
  say(format("{} {} {}", [s1, f1, s2]))
};

export main;
