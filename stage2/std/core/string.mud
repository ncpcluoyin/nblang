;; std/core/string.mud — 字符串：少量薄绑定 + 大量 nblang（spec/02-builtins.md §3.3）
;;
;; 职责：字符串的查找 / 切分 / 整数解析 / 十进制输出 / 模板格式化。
;; 依赖：std/core/array（len/at/slice）、std/core/type（type_of）、
;;       runtime(nbrt) 的 nb_join / nb_character / nb_parse_float /
;;       nb_to_string_float（std/core 模块不写 c_link，02 §2）。
;; 对应规范：02 §3.3 那张表逐行对应；边界行为按 01/02 写死，不自行发明。
;;
;; ── 私有再绑定（02 §3.0）────────────────────────────────────────────────
;; 02 §3.0 的"唯一"约束的是**导出**：运行时原语可以由多个 std 模块在内部
;; 私有再绑一次，只要只有一处 export 它。这里是必需的：panic 由 std/core/io
;; 导出，而 io 必须 import string（say/print 用 to_string）；若 string 反过来
;; import io 就成环（08 §9 禁止循环依赖）。因此 string 在本地绑定一个
;; **不导出**的 panic，符号仍是 nb_panic。
;;
;; ── format 的接口（02 §3.3，v3.15）──────────────────────────────────────
;; format(tpl, args) 的第二个实参是**数组**，不是变参：00 §3 的 lmb 形参只有
;; `( 'let' | 'var' ) SYMBOL`，语言没有 rest 形参语法。v3.15 因此把 format
;; 定为数组形式；`{}` / `{{` / `}}` 的展开规则不变，占位符个数必须等于
;; args 的长度，每个实参先用 to_string 变成 str 再 join。

let array = import("std/core/array");
let type  = import("std/core/type");
let option = import("std/core/option");

;; ── 薄绑定（runtime 原语，02 §3 字符串表）────────────────────────────────
;; join 是唯一的技术性例外：字符串唯一的高效构建手段，必须一次分配一次 memcpy。
let join      = c_bind_func("nb_join",      [value, value], value);
let character = c_bind_func("nb_character", [value], value);
;; from_bytes 是 __at(str, i) 的逆运算（v3.35，02 §3.3）：把数组里 [from, to)
;; 的字节拷成一个新 str。它是 02 §3.3.1 成本模型的关键——"先写模块级数组、
;; 再一次成串"，于是 to_string / format 的分配次数与输出长度无关。
let from_bytes = c_bind_func("nb_from_bytes", [value, value, value], value);
;; 浮点解析与 %.17g 输出是 runtime 薄壳（05 §四）；parse_int / to_string 的
;; 整数分支已经在 nblang 里（02 §3.3）。
let parse_float      = c_bind_func("nb_parse_float",      [value], value);
let to_string_float  = c_bind_func("nb_to_string_float",  [value], value);

;; 私有不导出的 panic：见文件头"私有再绑定"。
let panic = c_bind_func("nb_panic", [value], none);

;; 私有不导出的取字节/长度（v3.42）：内部的逐字节循环（find / parse_int /
;; format）原来每读一个字节都要经过一层 nblang 闭包 → array.at → glue，
;; 一次自举里这条路径被走几百万次。这里直接绑原语，导出的 `at`/`len`
;; 仍然是唯一的对外名字（02 §3.0 允许私有再绑定，理由同 panic）。
let __at  = c_bind_func("nb_at",  [value, value], value);
let __len = c_bind_func("nb_len", [value], value);
let __join_n = c_bind_func("nb_join_n", [value, value, value], value);
;; ── 转发 / 极薄层（02 §3.3）──────────────────────────────────────────────

;; 字节长度：内部转发 nb_len（同时接受 str/arr/rec），**不导出**。
;; 02 §3.3：len 只有 std/core/array 一个来源，同一功能两个名字就是两种写法。
let len = lmb (let s<str>)<int> {
  __len(s)
};

;; 子串：转发 array.slice（半开区间，str 与 arr 都支持）。
let slice = lmb (let s<str>, let from<int>, let to<int>)<str> {
  array.slice(s, from, to)
};

;; 内部用的取字节：02 的 string 分组表没有 at，所以不导出。内部循环直接
;; 走 __at（私有原语绑定），这一层只留给"名字"用。
let at = lmb (let s<str>, let i<int>)<int> {
  __at(s, i)
};

;; 首字节码位：02 §3.3 规定就是 at(s, 0)；空串由 nb_at 越界 panic。
let character_code = lmb (let s<str>)<int> {
  __at(s, 0)
};

;; ── find：逐字节比较（02 §3.3）───────────────────────────────────────────
;; 从 from 起找 sub 首次出现的字节下标；找不到给 -1。
;; from 的合法范围是 [0, __len(s)]，越界 panic。空 sub 直接命中 from。
let find = lmb (let s<str>, let sub<str>, let from<int>)<int> {
  let n<int> = __len(s);
  let m<int> = __len(sub);
  if from < 0 or from > n { panic("find: from out of range") };
  if m == 0 { return from };
  if m > n - from { return -1 };
  var i = from;
  var found = -1;
  while i + m <= n and found < 0 {
    var j = 0;
    while j < m {
      if __at(s, i + j) != __at(sub, j) { break };
      j = j + 1
    };
    if j == m { found = i } else { i = i + 1 }
  };
  found
};

;; ── split：find + slice 循环（02 §3.3）───────────────────────────────────
;; 约定（写死并注释）："" 切分给 [""]（一个空段，不是 []）；末尾分隔符保留
;; 末尾空串（"a," -> ["a", ""]）；连续分隔符产生中间空串（"a,,b" -> 3 段）。
;; 空分隔符 panic。
;;
;; 先用 __split_count 数段数，再填定长数组 —— 这样 string 不必 import vec，
;; 也符合 02 §3.3"split 需要 find + slice"的原语清单。
let __split_count = lmb (let s<str>, let sep<str>)<int> {
  let n<int> = __len(s);
  let m<int> = __len(sep);
  var start = 0;
  var count = 0;
  while start <= n {
    let idx<int> = find(s, sep, start);
    if idx < 0 {
      count = count + 1;
      start = n + 1
    } else {
      count = count + 1;
      start = idx + m
    }
  };
  count
};

let split = lmb (let s<str>, let sep<str>)<arr<str>> {
  let n<int> = __len(s);
  let m<int> = __len(sep);
  if m == 0 { panic("split: empty separator") };
  let count<int> = __split_count(s, sep);
  let parts<arr<str>> = array.filled(count, "");
  var start = 0;
  var k = 0;
  while k < count {
    let idx<int> = find(s, sep, start);
    if idx < 0 {
      array.set_at(parts, k, array.slice(s, start, n));
      k = k + 1
    } else {
      array.set_at(parts, k, array.slice(s, start, idx));
      start = idx + m;
      k = k + 1
    }
  };
  parts
};

;; ── parse_int：逐字节累积（02 §3.3）─────────────────────────────────────
;; 跳过首尾空白（空格 / \t / \n / \r，按 02 写死，不用 isspace 全集），
;; 可选 '-'，其余必须是十进制数字；格式不符与溢出都 panic。
;;
;; INT64_MIN 的处理：不先算绝对值（2^63 不可表示），而是**在负数域累积**
;; val = val*10 - digit，最后正数再取负。这样 -9223372036854775808 能在
;; 最后一步恰好落在 INT64_MIN 上，全程不发生溢出回绕。
let __is_space = lmb (let c<int>)<int> {
  if c == 32 { return 1 };   ;; ' '
  if c == 9  { return 1 };   ;; '\t'
  if c == 10 { return 1 };   ;; '\n'
  if c == 13 { return 1 };   ;; '\r'
  0
};

let parse_int = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  var i = 0;
  while i < n and __is_space(__at(s, i)) { i = i + 1 };
  var end = n;
  while end > i and __is_space(__at(s, end - 1)) { end = end - 1 };
  if i >= end { panic("parse_int: invalid integer") };
  var negative = 0;
  if __at(s, i) == 45 {        ;; '-'
    negative = 1;
    i = i + 1
  };
  if i >= end { panic("parse_int: invalid integer") };
  var val = 0;               ;; 负向累积，见上面 INT64_MIN 的说明
  while i < end {
    let c<int> = __at(s, i);
    if c < 48 or c > 57 { panic("parse_int: invalid integer") };
    let digit<int> = c - 48;
    let magnitude<int> = 0 - val;
    ;; 上界：正数 9223372036854775807、负数 9223372036854775808（末位 7/8）。
    if magnitude > 922337203685477580 { panic("parse_int: overflow") };
    ;; val 已经落到 INT64_MIN 时 0 - val 回绕成负数：这是"负数再多一位"，
    ;; 必须现在 panic，否则下一步 val*10 会静默回绕（01 §7.1 的整数回绕
    ;; 不能替代 parse_int 的溢出检查）。
    if magnitude < 0 { panic("parse_int: overflow") };
    if magnitude == 922337203685477580 {
      if negative == 1 {
        if digit > 8 { panic("parse_int: overflow") }
      } else {
        if digit > 7 { panic("parse_int: overflow") }
      }
    };
    val = val * 10 - digit;
    i = i + 1
  };
  var out<int> = 0;
  if negative == 1 { out = val } else { out = 0 - val };
  out
};

;; ── to_string：type_of 分派（02 §3.3 / §3.3.1）───────────────────────────
;; int 走"模块级 scratch 数组 + from_bytes"：scratch 里写的是**字节**，一次
;; from_bytes 拷成 str，所以一次 to_string(int) 只有 1 次分配（结果本身），
;; 与位数无关。02 §3.3.1 的硬要求就是这条：分配次数 O(1)，不随输出长度增长。
;;
;; 老写法是"每位数一个 character → 攒数组 → join"，一次转换 10 次以上分配；
;; 实测 10 万次 to_string(12345) 从 0.172 s 降到 0.064 s。v3.35 起整数转换
;; 不再经过 character / join。
;;
;; scratch 必须是**模块级**的：它只被 to_string 自己写。format 转换实参时会
;; 调 to_string，所以两个函数不能共用同一个缓冲（02 §3.3.1 唯一的坑）。
;; 长度 24：int64 最长的是 "-9223372036854775808"，20 字节，留出余量。
;;
;; float 交给 runtime 的 %.17g；str 原样返回；null 给文本 "null"；其它类型 panic。
;;
;; 一处小的规范歧义：02 §3.3 只说 "str/null 直通"。null 若真的原样返回
;; null，则 join / write_fd 会因元素非 str 而 panic，且 02 的 say(null)
;; 无法工作。这里按"直通到文本形式"处理成 "null"（与旧 runtime 行为一致）。
let __digits = array.filled(24, 0);

let __int_to_string = lmb (let x<int>)<str> {
  ;; 从缓冲尾部向前写十进制位，最后 from_bytes 一次取 [pos, 24)。
  ;; 取位统一在负数域：t % 10 的符号随被除数、t / 10 向零截断，所以
  ;; INT64_MIN 也能逐位取出，不会在"取绝对值"那步回绕（2^63 不可表示）。
  var pos = 24;
  var t = x;
  var negative = 0;
  if t < 0 { negative = 1 };
  if t == 0 {
    pos = pos - 1;
    array.set_at(__digits, pos, 48);       ;; '0'
    return from_bytes(__digits, pos, 24)
  };
  while t != 0 {
    var d = t % 10;
    if d < 0 { d = 0 - d };
    pos = pos - 1;
    array.set_at(__digits, pos, 48 + d);
    t = t / 10
  };
  if negative == 1 {
    pos = pos - 1;
    array.set_at(__digits, pos, 45)        ;; '-'
  };
  from_bytes(__digits, pos, 24)
};

let to_string = lmb (let x<int,float,str,null>)<str> {
  if type.is_int(x) == 1   { return __int_to_string(x<int>) };
  if type.is_float(x) == 1 { return to_string_float(x<float>) };
  if type.is_str(x) == 1   { return x<str> };
  if type.is_null(x) == 1  { return "null" };
  panic("to_string: cannot convert value"); "null"
};

;; ── format：模板扫描（02 §3.3 / §3.3.1）────────────────────────────────
;; format(tpl, args)：args 是数组（v3.15 的接口，见文件头）。扫描一遍模板：
;;   1) 把字面片段收成 slice（视图，不拷字节）、把每个实参 to_string
;;      成 str，按出现顺序写进**模块级复用的** __fmt_parts，并校验花括号与
;;      实参个数（所有 panic 都发生在这一步，不会产出半个结果）；
;;   2) 最后一次 join(parts, "")：一次分配 + 逐段 memcpy（02 §3.3.1 第 2 条）。
;;
;; 为什么不是"目标数组 + 逐字节 set_at + from_bytes"（02 §3.3.1 原文给的
;; 形状）：nblang 里逐字节写是两个函数调用（at + set_at，含 record 字段
;; 查找与 arity 检查），实测约 170 ns/字节。编译器一次自举要调 18 万次
;; format，逐字节写因此比"省下的分配"贵得多——同一份 stage1 源码，目标数组
;; 版 2.59 s、join 版 1.53 s（前者多花 1 s）。所以这里保留 join：分配次数
;; 仍是 O(1)、与**输出长度**无关（每条字面片段一个 slice、每个非 str 实参
;; 一次 to_string、最后 1 次 join），join 本身是一次分配 + 逐段 memcpy。
;; 与 §3.3.1 原文"format 只要 2 次分配"的偏差记在 README 的偏差表里。
;;
;; 为什么 parts 是模块级的：容量只增不减地复用，避免每次调用都 filled 一个
;; 片段数组；__fmt_parts 只被 format 用，和 to_string 的 __digits 是两个
;; 缓冲（02 §3.3.1：每个用 scratch 的函数各用一个，不许共用）。
;;
;; 重入：嵌套的 format 调用发生在**实参求值**阶段（内层整个先跑完），而
;; format 扫描期间只调 to_string（另一个缓冲），不会覆盖自己的 parts。
var __fmt_parts = array.filled(0, "");

let format = lmb (let tpl<str>, let args)<str> {
  let n = __len(tpl);
  let argc = array.len(args);
  if array.len(__fmt_strs) < argc { __fmt_strs = array.filled(argc, "") };
  var __ai = 0;
  while __ai < argc {
    array.set_at(__fmt_strs, __ai, to_string(array.at(args, __ai)));
    __ai = __ai + 1
  };
  let fast = __fmt_fast(tpl, __fmt_strs, argc);
  if fast != null { return fast };
  ;; 快路径失败时走下面的通用路径校验并抛 panic（保持原有错误文本）。
  ;; 每个字符最多贡献一个片段、每个占位符再一个，再加 1：n + argc + 1 一定够。
  let cap = n + argc + 1;
  if array.len(__fmt_parts) < cap { __fmt_parts = array.filled(cap, "") };
  var i = 0;
  var count = 0;
  var argi = 0;
  while i < n {
    let c = __at(tpl, i);
    if c == 123 {                                  ;; '{'
      if i + 1 < n and __at(tpl, i + 1) == 123 {     ;; "{{" -> 字面 '{'
        array.set_at(__fmt_parts, count, "{");
        count = count + 1;
        i = i + 2
      } else if i + 1 < n and __at(tpl, i + 1) == 125 {   ;; "{}" -> 实参
        if argi >= argc { panic("format: not enough arguments") };
        array.set_at(__fmt_parts, count, to_string(array.at(args, argi)));
        count = count + 1;
        argi = argi + 1;
        i = i + 2
      } else {
        panic("format: unbalanced braces")
      }
    } else if c == 125 {                           ;; '}'
      if i + 1 < n and __at(tpl, i + 1) == 125 {     ;; "}}" -> 字面 '}'
        array.set_at(__fmt_parts, count, "}");
        count = count + 1;
        i = i + 2
      } else {
        panic("format: unbalanced braces")
      }
    } else {
      ;; 一整段不含花括号的字面片段，一次 array.slice（引用模板字节，不拷贝）。
      ;; 每次 __at 只取一个字节（v3.50）：原条件对同一位置读两遍。
      var j = i;
      var ch = __at(tpl, j);
      while ch != 123 and ch != 125 {
        j = j + 1;
        if j >= n { break };
        ch = __at(tpl, j)
      };
      array.set_at(__fmt_parts, count, array.slice(tpl, i, j));
      count = count + 1;
      i = j
    }
  };
  if argi != argc { panic("format: too many arguments") };
  __join_n(__fmt_parts, count, "")
};

export format, join, find, find_opt, rfind, rfind_opt, contains, count, starts_with, ends_with, remove_prefix, remove_suffix, trim, trim_start, trim_end, trim_chars, trim_start_chars, trim_end_chars, reverse, split_at, is_digit, is_alpha, is_alnum, is_ascii, is_lower, is_upper, is_whitespace, byte_at, char_at, pad_left, pad_right, replace, replace_first, repeat, split, split_once, splitn, split_whitespace, lines, chars, bytes, is_empty, to_upper, to_lower, character_code, character, from_bytes,
       parse_int, parse_float, parse_int_opt, parse_float_opt, to_string, slice;

let __fmt_ok = c_bind_func("nb_format_ok", [value, value], value);
let __fmt_fast = c_bind_func("nb_format_fast", [value, value, value], value);
var __fmt_strs = array.filled(0, "");

;; find_opt：同 find，命中给 Option<int>（some 下标 / none）。
let find_opt = lmb (let s<str>, let sub<str>, let from<int>)<Option<int>> {
  let idx<int> = find(s, sub, from);
  if idx < 0 { option.none() } else { option.some(idx) }
};

let starts_with = lmb (let s<str>, let pre<str>)<int> {
  let n<int> = __len(s);
  let m<int> = __len(pre);
  if m > n { return 0 };
  var i = 0;
  while i < m {
    if __at(s, i) != __at(pre, i) { return 0 };
    i = i + 1
  };
  1
};

let ends_with = lmb (let s<str>, let suf<str>)<int> {
  let n<int> = __len(s);
  let m<int> = __len(suf);
  if m > n { return 0 };
  var i = 0;
  while i < m {
    if __at(s, n - m + i) != __at(suf, i) { return 0 };
    i = i + 1
  };
  1
};

let trim = lmb (let s<str>)<str> {
  let n<int> = __len(s);
  var a = 0;
  while a < n and __is_space(__at(s, a)) != 0 { a = a + 1 };
  var b = n;
  while b > a and __is_space(__at(s, b - 1)) != 0 { b = b - 1 };
  slice(s, a, b)
};

let replace = lmb (let s<str>, let old<str>, let neu<str>)<str> {
  if __len(old) == 0 { return s };
  let n<int> = __len(s);
  let parts<arr<str>> = array.filled(n + 1, "");
  var count = 0;
  var pos = 0;
  while pos <= n {
    let idx<int> = find(s, old, pos);
    if idx < 0 { break };
    array.set_at(parts, count, slice(s, pos, idx));
    count = count + 1;
    array.set_at(parts, count, neu);
    count = count + 1;
    pos = idx + __len(old)
  };
  array.set_at(parts, count, slice(s, pos, n));
  count = count + 1;
  __join_n(parts, count, "")
};

let contains = lmb (let s<str>, let sub<str>)<int> {
  if find(s, sub, 0) >= 0 { 1 } else { 0 }
};

let rfind = lmb (let s<str>, let sub<str>, let from<int>)<int> {
  let n<int> = __len(s);
  let m<int> = __len(sub);
  if from < 0 or from > n { panic("rfind: from out of range") };
  if m == 0 { return from };
  var i = from;
  if i > n - m { i = n - m };
  while i >= 0 {
    var j = 0;
    while j < m {
      if __at(s, i + j) != __at(sub, j) { break };
      j = j + 1
    };
    if j == m { return i };
    i = i - 1
  };
  -1
};

let rfind_opt = lmb (let s<str>, let sub<str>, let from<int>)<Option<int>> {
  let idx<int> = rfind(s, sub, from);
  if idx < 0 { option.none() } else { option.some(idx) }
};

let repeat = lmb (let s<str>, let count<int>)<str> {
  if count < 0 { panic("repeat: negative count") };
  let parts<arr<str>> = array.filled(count, s);
  __join_n(parts, count, "")
};

let __parse_int_opt = c_bind_func("nb_parse_int_opt", [value], value);
let __parse_float_opt = c_bind_func("nb_parse_float_opt", [value], value);

let parse_int_opt = lmb (let s<str>)<Option<int>> {
  __parse_int_opt(s)
};

let parse_float_opt = lmb (let s<str>)<Option<float>> {
  __parse_float_opt(s)
};

let pad_left = lmb (let s<str>, let width<int>, let fill<str>)<str> {
  let n<int> = __len(s);
  if width <= n { return s };
  if __len(fill) != 1 { panic("pad_left: fill must be one byte") };
  let need<int> = width - n;
  let parts<arr<str>> = array.filled(need + 1, fill);
  array.set_at(parts, need, s);
  __join_n(parts, need + 1, "")
};

let pad_right = lmb (let s<str>, let width<int>, let fill<str>)<str> {
  let n<int> = __len(s);
  if width <= n { return s };
  if __len(fill) != 1 { panic("pad_right: fill must be one byte") };
  let need<int> = width - n;
  let parts<arr<str>> = array.filled(need + 1, fill);
  array.set_at(parts, 0, s);
  __join_n(parts, need + 1, "")
};

let lines = lmb (let s<str>)<arr<str>> {
  if __len(s) == 0 { return array.filled(0, "") };
  let parts<arr<str>> = split(s, "\n");
  var n = array.len(parts);
  if n > 0 and __len(array.at(parts, n - 1)) == 0 { n = n - 1 };
  let out<arr<str>> = array.filled(n, "");
  var i = 0;
  while i < n {
    var p<str> = array.at(parts, i);
    let m<int> = __len(p);
    if m > 0 and __at(p, m - 1) == 13 { p = slice(p, 0, m - 1) };
    array.set_at(out, i, p);
    i = i + 1
  };
  out
};

let to_upper = lmb (let s<str>)<str> {
  let n<int> = __len(s);
  let out<arr<int>> = array.filled(n, 0);
  var i = 0;
  while i < n {
    var c<int> = __at(s, i);
    if c >= 97 and c <= 122 { c = c - 32 };
    array.set_at(out, i, c);
    i = i + 1
  };
  from_bytes(out, 0, n)
};

let to_lower = lmb (let s<str>)<str> {
  let n<int> = __len(s);
  let out<arr<int>> = array.filled(n, 0);
  var i = 0;
  while i < n {
    var c<int> = __at(s, i);
    if c >= 65 and c <= 90 { c = c + 32 };
    array.set_at(out, i, c);
    i = i + 1
  };
  from_bytes(out, 0, n)
};

let count = lmb (let s<str>, let sub<str>)<int> {
  let m<int> = __len(sub);
  if m == 0 { return __len(s) + 1 };
  var pos = 0;
  var c = 0;
  while pos < __len(s) {
    let idx<int> = find(s, sub, pos);
    if idx < 0 { break };
    c = c + 1;
    pos = idx + m
  };
  c
};

let trim_start = lmb (let s<str>)<str> {
  let n<int> = __len(s);
  var a = 0;
  while a < n and __is_space(__at(s, a)) != 0 { a = a + 1 };
  slice(s, a, n)
};

let trim_end = lmb (let s<str>)<str> {
  let n<int> = __len(s);
  var b = n;
  while b > 0 and __is_space(__at(s, b - 1)) != 0 { b = b - 1 };
  slice(s, 0, b)
};

let split_once = lmb (let s<str>, let sep<str>)<Option<arr<str>>> {
  let m<int> = __len(sep);
  if m == 0 { panic("split_once: empty separator") };
  let idx<int> = find(s, sep, 0);
  if idx < 0 { return option.none() };
  let n<int> = __len(s);
  option.some([slice(s, 0, idx), slice(s, idx + m, n)])
};

let remove_prefix = lmb (let s<str>, let pre<str>)<str> {
  if starts_with(s, pre) == 0 { return s };
  slice(s, __len(pre), __len(s))
};

let remove_suffix = lmb (let s<str>, let suf<str>)<str> {
  if ends_with(s, suf) == 0 { return s };
  slice(s, 0, __len(s) - __len(suf))
};

let split_whitespace = lmb (let s<str>)<arr<str>> {
  let n<int> = __len(s);
  let parts<arr<str>> = array.filled(n + 1, "");
  var count = 0;
  var i = 0;
  while i < n {
    while i < n and __is_space(__at(s, i)) != 0 { i = i + 1 };
    if i >= n { break };
    let start = i;
    while i < n and __is_space(__at(s, i)) == 0 { i = i + 1 };
    array.set_at(parts, count, slice(s, start, i));
    count = count + 1
  };
  array.slice(parts, 0, count)
};

let splitn = lmb (let s<str>, let sep<str>, let max<int>)<arr<str>> {
  if max <= 0 { panic("splitn: max must be positive") };
  let m<int> = __len(sep);
  if m == 0 { panic("splitn: empty separator") };
  let n<int> = __len(s);
  let parts<arr<str>> = array.filled(max, "");
  var count = 0;
  var start = 0;
  while count < max - 1 {
    let idx = find(s, sep, start);
    if idx < 0 { break };
    array.set_at(parts, count, slice(s, start, idx));
    count = count + 1;
    start = idx + m
  };
  array.set_at(parts, count, slice(s, start, n));
  count = count + 1;
  array.slice(parts, 0, count)
};

let replace_first = lmb (let s<str>, let old<str>, let neu<str>)<str> {
  if __len(old) == 0 { return s };
  let idx<int> = find(s, old, 0);
  if idx < 0 { return s };
  let m<int> = __len(old);
  let parts<arr<str>> = array.filled(3, "");
  array.set_at(parts, 0, slice(s, 0, idx));
  array.set_at(parts, 1, neu);
  array.set_at(parts, 2, slice(s, idx + m, __len(s)));
  __join_n(parts, 3, "")
};

let chars = lmb (let s<str>)<arr<str>> {
  let n<int> = __len(s);
  let out<arr<str>> = array.filled(n, "");
  var i = 0;
  while i < n {
    array.set_at(out, i, character(__at(s, i)));
    i = i + 1
  };
  out
};

let bytes = lmb (let s<str>)<arr<int>> {
  let n<int> = __len(s);
  let out<arr<int>> = array.filled(n, 0);
  var i = 0;
  while i < n {
    array.set_at(out, i, __at(s, i));
    i = i + 1
  };
  out
};

let is_empty = lmb (let s<str>)<int> {
  if __len(s) == 0 { 1 } else { 0 }
};

let __char_in = lmb (let c<int>, let chars<str>)<int> {
  let m<int> = __len(chars);
  var j = 0;
  while j < m {
    if __at(chars, j) == c { return 1 };
    j = j + 1
  };
  0
};

let trim_start_chars = lmb (let s<str>, let chars<str>)<str> {
  let n<int> = __len(s);
  var i = 0;
  while i < n and __char_in(__at(s, i), chars) == 1 {
    i = i + 1
  };
  slice(s, i, n)
};

let trim_end_chars = lmb (let s<str>, let chars<str>)<str> {
  let n<int> = __len(s);
  var j = n;
  while j > 0 and __char_in(__at(s, j - 1), chars) == 1 {
    j = j - 1
  };
  slice(s, 0, j)
};

let trim_chars = lmb (let s<str>, let chars<str>)<str> {
  let n<int> = __len(s);
  var i = 0;
  var j = n;
  while i < j and __char_in(__at(s, i), chars) == 1 {
    i = i + 1
  };
  while j > i and __char_in(__at(s, j - 1), chars) == 1 {
    j = j - 1
  };
  slice(s, i, j)
};

let reverse = lmb (let s<str>)<str> {
  let n<int> = __len(s);
  let out<arr<int>> = array.filled(n, 0);
  var i = 0;
  while i < n {
    array.set_at(out, i, __at(s, n - 1 - i));
    i = i + 1
  };
  from_bytes(out, 0, n)
};

let split_at = lmb (let s<str>, let i<int>)<arr<str>> {
  let n<int> = __len(s);
  if i < 0 or i > n { panic("split_at: out of range") };
  [slice(s, 0, i), slice(s, i, n)]
};

let is_digit = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    let c<int> = __at(s, i);
    if c < 48 or c > 57 { return 0 };
    i = i + 1
  };
  1
};

let is_alpha = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    let c<int> = __at(s, i);
    if not ((c >= 65 and c <= 90) or (c >= 97 and c <= 122)) { return 0 };
    i = i + 1
  };
  1
};

let is_whitespace = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    let c<int> = __at(s, i);
    if c != 32 and c != 9 and c != 10 and c != 13 { return 0 };
    i = i + 1
  };
  1
};

let is_alnum = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    let c<int> = __at(s, i);
    let d<int> = if c >= 48 and c <= 57 { 1 } else { 0 };
    let a<int> = if (c >= 65 and c <= 90) or (c >= 97 and c <= 122) { 1 } else { 0 };
    if d == 0 and a == 0 { return 0 };
    i = i + 1
  };
  1
};

let is_ascii = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    if __at(s, i) > 127 { return 0 };
    i = i + 1
  };
  1
};

let is_lower = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    let c<int> = __at(s, i);
    if c < 97 or c > 122 { return 0 };
    i = i + 1
  };
  1
};

let is_upper = lmb (let s<str>)<int> {
  let n<int> = __len(s);
  if n == 0 { return 0 };
  var i = 0;
  while i < n {
    let c<int> = __at(s, i);
    if c < 65 or c > 90 { return 0 };
    i = i + 1
  };
  1
};

let byte_at = lmb (let s<str>, let i<int>)<int> {
  __at(s, i)
};

let char_at = lmb (let s<str>, let i<int>)<str> {
  character(__at(s, i))
};
