;; std/core/string.mud — 字符串：少量薄绑定 + 大量 nblang（spec/02-builtins.md §3.3）
;;
;; 职责：字符串的查找 / 切分 / 整数解析 / 十进制输出 / 模板格式化。
;; 依赖：std/core/array（len/at/slice）、std/core/type（type_of）、
;;       runtime(nbrt) 的 nb_join / nb_character / nb_parse_float /
;;       nb_to_string_float（v3.13 的 std/core 模块不写 c_link）。
;; 对应规范：02 §3.3 那张表逐行对应；边界行为按 01/02 写死，不自行发明。
;;
;; ── 关于 c_bind_func("nb_panic") 的说明（对 02 §3.0 的必要偏离）─────────────
;; 02 §3.0 要求"每个原语由且仅由一个 std/core 模块导出"。但 io.panic 位于
;; std/core/io，而 io 必须 import string（say/print 用 to_string），若 string
;; 反过来 import io 就成环（08 §9 明确禁止循环依赖）。因此 string 在本地
;; 绑定一个**不导出**的 panic 作为内部失败通道：符号仍是 nb_panic，只是
;; 不走 io。这是循环依赖下唯一可行的最小偏离，等 io 与 string 拆分（或
;; panic 归到一个更底层的模块）后应消掉。
;;
;; ── 关于 format 接口的规范缺口（务必先读）────────────────────────────────
;; 02 §3.3 与 guide §7 的调用形态是 format(tpl, ...rest)，即**变长实参**；
;; 02 §1 说 rest 是"变长通道"，但 00 §3 的文法里 lmb 的参数只有
;; `( 'let' | 'var' ) SYMBOL` 固定形参，语言没有 rest 形参语法，rest 角色
;; 也只在 c_bind_func 里被 parser 接受。也就是说：**用 nblang 写不出
;; format(tpl, …rest)**，这是冻结规范内部的冲突，不是实现问题。
;;
;; 本文件的处理：把 format 实现成两参形式 format(tpl, args)，args 是数组，
;; 行为（`{}` / `{{` / `}}`、个数必须相等、花括号成对）与 02 §3.3 完全一致，
;; 并在 export 里保留 format 这个名字。一旦规范补上变参语法，只需把这里
;; 改成变参声明并把 io/用户调用点还原，算法不变。此接口视为**待定**。

let array = import("std/core/array");
let type  = import("std/core/type");

;; ── 薄绑定（runtime 原语，02 §3 字符串表）────────────────────────────────
;; join 是唯一的技术性例外：字符串唯一的高效构建手段，必须一次分配一次 memcpy。
let join      = c_bind_func("nb_join",      [value, str], value);
let character = c_bind_func("nb_character", [int], value);
;; 浮点解析与 %.17g 输出是 runtime 薄壳（05 §四）；parse_int / to_string 的
;; 整数分支已经在 nblang 里（02 §3.3）。
let parse_float      = c_bind_func("nb_parse_float",      [str], value);
let to_string_float  = c_bind_func("nb_to_string_float",  [float], value);

;; 私有不导出的 panic：见文件头对 02 §3.0 的偏离说明。
let panic = c_bind_func("nb_panic", [str], none);

;; ── 转发 / 极薄层（02 §3.3）──────────────────────────────────────────────

;; 字节长度：转发 array.len（nb_len 同时接受 str/arr/rec）。
let len = lmb (let s) {
  array.len(s)
};

;; 子串：转发 array.slice（半开区间，str 与 arr 都支持）。
let slice = lmb (let s, let from, let to) {
  array.slice(s, from, to)
};

;; 内部用的取字节：02 的 string 分组表没有 at，所以不导出。
let at = lmb (let s, let i) {
  array.at(s, i)
};

;; 首字节码位：02 §3.3 规定就是 at(s, 0)；空串由 nb_at 越界 panic。
let character_code = lmb (let s) {
  at(s, 0)
};

;; ── find：逐字节比较（02 §3.3）───────────────────────────────────────────
;; 从 from 起找 sub 首次出现的字节下标；找不到给 -1。
;; from 的合法范围是 [0, len(s)]，越界 panic。空 sub 直接命中 from。
let find = lmb (let s, let sub, let from) {
  let n = len(s);
  let m = len(sub);
  if from < 0 or from > n { panic("find: from out of range") };
  if m == 0 { return from };
  if m > n - from { return -1 };
  var i = from;
  var found = -1;
  while i + m <= n and found < 0 {
    var j = 0;
    while j < m {
      if at(s, i + j) != at(sub, j) { break };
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
let __split_count = lmb (let s, let sep) {
  let n = len(s);
  let m = len(sep);
  var start = 0;
  var count = 0;
  while start <= n {
    let idx = find(s, sep, start);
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

let split = lmb (let s, let sep) {
  let n = len(s);
  let m = len(sep);
  if m == 0 { panic("split: empty separator") };
  let count = __split_count(s, sep);
  let parts = array.filled(count, "");
  var start = 0;
  var k = 0;
  while k < count {
    let idx = find(s, sep, start);
    if idx < 0 {
      array.set_at(parts, k, slice(s, start, n));
      k = k + 1
    } else {
      array.set_at(parts, k, slice(s, start, idx));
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
let __is_space = lmb (let c) {
  if c == 32 { return 1 };   ;; ' '
  if c == 9  { return 1 };   ;; '\t'
  if c == 10 { return 1 };   ;; '\n'
  if c == 13 { return 1 };   ;; '\r'
  0
};

let parse_int = lmb (let s) {
  let n = len(s);
  var i = 0;
  while i < n and __is_space(at(s, i)) { i = i + 1 };
  var end = n;
  while end > i and __is_space(at(s, end - 1)) { end = end - 1 };
  if i >= end { panic("parse_int: invalid integer") };
  var negative = 0;
  if at(s, i) == 45 {        ;; '-'
    negative = 1;
    i = i + 1
  };
  if i >= end { panic("parse_int: invalid integer") };
  var val = 0;               ;; 负向累积，见上面 INT64_MIN 的说明
  while i < end {
    let c = at(s, i);
    if c < 48 or c > 57 { panic("parse_int: invalid integer") };
    let digit = c - 48;
    let magnitude = 0 - val;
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
  if negative == 1 { val } else { 0 - val }
};

;; ── to_string：type_of 分派（02 §3.3）───────────────────────────────────
;; int 走十进制循环（character + join），负号单独处理；float 交给 runtime
;; 的 %.17g；str 原样返回；null 给文本 "null"；其它类型 panic。
;;
;; 一处小的规范歧义：02 §3.3 只说 "str/null 直通"。null 若真的原样返回
;; null，则 join / write_fd 会因元素非 str 而 panic，且 02 的 say(null)
;; 无法工作。这里按"直通到文本形式"处理成 "null"（与旧 runtime 行为一致）。
let __int_to_string = lmb (let x) {
  if x == 0 { return "0" };
  let negative = x < 0;
  var n = x;
  ;; 统一在负数域取位：n % 10 的符号随被除数，n / 10 向零截断，所以
  ;; INT64_MIN 也不会在取位前溢出。
  if negative == 0 { n = 0 - n };
  let digits = array.filled(20, "");
  var count = 0;
  while n < 0 {
    let d = 0 - (n % 10);
    array.set_at(digits, count, character(48 + d));
    count = count + 1;
    n = n / 10
  };
  var width = count;
  if negative == 1 { width = width + 1 };
  let out = array.filled(width, "");
  if negative == 1 { array.set_at(out, 0, "-") };
  var i = 0;
  while i < count {
    ;; 反向填：digits 是个位在前。
    array.set_at(out, i + (width - count), array.at(digits, count - 1 - i));
    i = i + 1
  };
  join(out, "")
};

let to_string = lmb (let x) {
  let t = type.type_of(x);
  if t == "int"   { return __int_to_string(x) };
  if t == "float" { return to_string_float(x) };
  if t == "str"   { return x };
  if t == "null"  { return "null" };
  panic("to_string: cannot convert value")
};

;; ── format：模板扫描（02 §3.3；接口待定，见文件头）──────────────────────
;; format(tpl, args)：args 是数组。扫 {} / {{ / }}，把字面片段和
;; to_string(args[i]) 攒进定长数组，最后一次 join。占位符数必须等于 args
;; 长度，花括号不成对都 panic。
;;
;; 数组容量上界：每个字符最多贡献一个片段，再加每个占位符一个，所以
;; n + argc + 1 一定够。
let format = lmb (let tpl, let args) {
  let n = len(tpl);
  let argc = array.len(args);
  let parts = array.filled(n + argc + 1, "");
  var i = 0;
  var count = 0;
  var argi = 0;
  while i < n {
    let c = at(tpl, i);
    if c == 123 {                                  ;; '{'
      if i + 1 < n and at(tpl, i + 1) == 123 {     ;; "{{" -> 字面 '{'
        array.set_at(parts, count, character(123));
        count = count + 1;
        i = i + 2
      } else if i + 1 < n and at(tpl, i + 1) == 125 {   ;; "{}" -> 实参
        if argi >= argc { panic("format: not enough arguments") };
        array.set_at(parts, count, to_string(array.at(args, argi)));
        count = count + 1;
        argi = argi + 1;
        i = i + 2
      } else {
        panic("format: unbalanced braces")
      }
    } else if c == 125 {                           ;; '}'
      if i + 1 < n and at(tpl, i + 1) == 125 {     ;; "}}" -> 字面 '}'
        array.set_at(parts, count, character(125));
        count = count + 1;
        i = i + 2
      } else {
        panic("format: unbalanced braces")
      }
    } else {
      ;; 一整段不含花括号的字面片段，一次 slice。
      var j = i;
      while j < n and at(tpl, j) != 123 and at(tpl, j) != 125 { j = j + 1 };
      array.set_at(parts, count, slice(tpl, i, j));
      count = count + 1;
      i = j
    }
  };
  if argi != argc { panic("format: too many arguments") };
  join(slice(parts, 0, count), "")
};

export format, join, find, split, character_code, character,
       parse_int, parse_float, to_string, len, slice;