;; tests/perf/strings.mud — 字符串构造路径的性能护栏（02 §3.3.1 v3.35）。
;;
;; 三个被测点来自构造路径的成本模型：to_string 一次转换、format 一次模板
;; 展开、join 一次拼接。输出是**微秒**（clock() 差值），阈值在
;; tests/perf.py 里，这里只负责测，不做判断——机器噪声落在 Python 侧处理。
;;
;; 测法：先各跑一遍预热，再计 N 次循环的总耗时。数字用整型微秒打印，
;; 避免 %.17g 的浮点尾巴（format 的输出本身也是被测量对象，少掺一件）。
;;
;; 不用 tests/cases/lib 的 prelude：性能用例要能独立编译（直接 import std），
;; 不依赖测试目录的模块搜索路径。
let string = import("std/core/string");
let time   = import("std/c/time");
let array  = import("std/core/array");
let type   = import("std/core/type");
let io     = import("std/core/io");

let format = string.format;
let join = string.join;
let to_string = string.to_string;
let filled = array.filled;
let len = array.len;

;; clock() 的差换算成微秒：ticks / CLOCKS_PER_SEC * 1e6。
let __us = lmb (let lo, let hi) {
  type.to_int(type.to_float(hi - lo) * 1000000.0 / type.to_float(time.clocks_per_sec))
};

let main = lmb () {
  ;; ---- 预热：把第一次调用的摩擦（arena 首块、分支预测）排除在测量外 ----
  to_string(12345);
  format("{}: {}", [1, 2]);
  join(["0123456789", "0123456789"], "");

  ;; 24: 10 万次 to_string(int)
  let t0 = time.clock();
  var i = 0;
  while i < 100000 {
    to_string(12345);
    i = i + 1
  };
  let ts = __us(t0, time.clock());

  ;; 25: 10 万次 format("{}: {}", [1, 2])
  let t1 = time.clock();
  i = 0;
  while i < 100000 {
    format("{}: {}", [1, 2]);
    i = i + 1
  };
  let tf = __us(t1, time.clock());

  ;; 26: join 10 万段、每段 10 字节 —— 盯 O(n)：总字节 1MB，若退化成反复
  ;; 追加/重分配就是 O(n^2)，会差出两个数量级。
  let parts = filled(100000, "0123456789");
  let t2 = time.clock();
  let joined = join(parts, "");
  let tj = __us(t2, time.clock());

  ;; 一行输出，键=微秒；perf.py 按 key=value 解析。
  io.write(io.stdout,
           format("to_string_us={} format_us={} join_us={} join_len={}\n",
                  [ts, tf, tj, len(joined)]))
};

export main;
