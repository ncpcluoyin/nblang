;; stage2/emit_ir.mud — 平坦、纯空格分词、计数器定界的 NBIR v1 发射器
;;
;; 设计目标（供手写 stage2/nbir.mud AT&T x86-64 后端直接消费）：
;;   1. 每行严格按单空格 " " 切分即可得到全部 token（无引号、无括号、无逗号、无冒号、无 =）；
;;   2. 字符串全部在顶部常量池以 hex 字节串表示：str @str_k <len> <hex>（零转义/零空格）；
;;   3. 零嵌套表达式：所有嵌套 IR 展平为前缀三地址指令（op dst arg1 arg2 ...）；
;;   4. 所有段与变长指令均带显式计数器（files N / strings N / globals N / funcs N / rcall dst fn N ...）；
;;   5. 去除 (void)env / (void)argv / (void)cur / drop 等 C 噪声行。

let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");
let map    = import("std/core/map");
let bytes  = import("std/core/bytes");

let __has_prefix = lmb (let s<str>, let p<str>)<int> {
  let m = array.len(p);
  if array.len(s) < m { return 0 };
  if string.slice(s, 0, m) == p { 1 } else { 0 }
};

let __has_suffix = lmb (let s<str>, let suf<str>)<int> {
  let n = array.len(s);
  let m = array.len(suf);
  if n < m { return 0 };
  if string.slice(s, n - m, n) == suf { 1 } else { 0 }
};

;; 按 id 对模块内函数做稳定插入排序（与 emit_c.__sorted_fns 一致）。
let __sorted_fns = lmb (let fns<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>>)<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>> {
  let out<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>> = array.slice(fns, 0, array.len(fns));
  var i<int> = 1;
  while i < array.len(out) {
    let key = array.at(out, i);
    var j<int> = i - 1;
    while j >= 0 {
      let prev = array.at(out, j);
      if prev.id <= key.id { break };
      array.set_at(out, j + 1, prev);
      j = j - 1
    };
    array.set_at(out, j + 1, key);
    i = i + 1
  };
  out
};

;; 把旧 IR 里的 C 转义字符串字面量（不含外层引号）解码为原始字节串。
let __unescape_str = lmb (let s<str>)<str> {
  let out<vec<str>> = vec.new();
  let n = array.len(s);
  var i = 0;
  while i < n {
    let b = string.byte_at(s, i);
    if b == 92 and i + 1 < n {
      let c = string.byte_at(s, i + 1);
      if c == 110 { vec.push(out, "\n"); i = i + 2 }
      else if c == 116 { vec.push(out, "\t"); i = i + 2 }
      else if c == 114 { vec.push(out, "\x0d"); i = i + 2 }
      else if c == 34 { vec.push(out, "\""); i = i + 2 }
      else if c == 92 { vec.push(out, "\\"); i = i + 2 }
      else if c == 120 and i + 3 < n {
        let hex = string.slice(s, i + 2, i + 4);
        vec.push(out, bytes.from_hex(hex));
        i = i + 4
      } else {
        vec.push(out, string.slice(s, i + 1, i + 2));
        i = i + 2
      }
    } else {
      vec.push(out, string.slice(s, i, i + 1));
      i = i + 1
    }
  };
  string.join(vec.to_array(out), "")
};

;; 把旧 IR 行切分成 token（保留 "..." 引号串为单个 token，供展平器解码）。
let __lex_ir_line = lmb (let line<str>)<arr<str>> {
  let out<vec<str>> = vec.new();
  let n = array.len(line);
  var i = 0;
  while i < n {
    while i < n and string.byte_at(line, i) == 32 { i = i + 1 };
    if i >= n { break };
    if string.byte_at(line, i) == 34 {
      let start = i;
      i = i + 1;
      while i < n {
        let b = string.byte_at(line, i);
        if b == 92 and i + 1 < n { i = i + 2 }
        else if b == 34 { i = i + 1; break }
        else { i = i + 1 }
      };
      vec.push(out, string.slice(line, start, i))
    } else {
      let start = i;
      while i < n and string.byte_at(line, i) != 32 { i = i + 1 };
      vec.push(out, string.slice(line, start, i))
    }
  };
  vec.to_array(out)
};

let __ty_from_code = lmb (let code<str>)<str> {
  if code == "1" { return "i64" };
  if code == "2" { return "f64" };
  "val"
};

let __intern_str = lmb (let st<record[str_map:map<str,str>, str_list:vec<record[sym:str, raw:str]>, ftmp:int]>, let raw<str>)<str> {
  if map.has(st.str_map, raw) == 1 {
    return map.get(st.str_map, raw)
  };
  let sym = string.format("@str_{}", [vec.len(st.str_list)]);
  map.put(st.str_map, raw, sym);
  vec.push(st.str_list, record[ sym: sym, raw: raw ]);
  sym
};

let __next_ftmp = lmb (let st<record[str_map:map<str,str>, str_list:vec<record[sym:str, raw:str]>, ftmp:int]>)<str> {
  let nm = string.format("%f{}", [st.ftmp]);
  st.ftmp = st.ftmp + 1;
  nm
};

;; 规范化操作数名字：t0 -> %t0，nbx_rt_1 -> %nbx_rt_1，nb_mod_x -> @nb_mod_x 等。
let __norm_op = lmb (let tok<str>)<str> {
  if tok == "null" or tok == "NULL" { return "null" };
  if __has_prefix(tok, "%") == 1 or __has_prefix(tok, "@") == 1 { return tok };
  if __has_prefix(tok, "nb_mod_") == 1 or __has_prefix(tok, "nbx_g_") == 1
     or __has_prefix(tok, "fn_") == 1 or __has_prefix(tok, "init_") == 1
     or __has_prefix(tok, "nb_") == 1 or __has_prefix(tok, "nbx_") == 1 {
    if __has_prefix(tok, "nbx_rt_") == 1 or __has_prefix(tok, "nbx_lv_") == 1
       or __has_prefix(tok, "nbx_sc_") == 1 or __has_prefix(tok, "nbx_sr_") == 1 {
      return string.format("%{}", [tok])
    };
    return string.format("@{}", [tok])
  };
  if tok == "cur" { return "%cur" };
  if __has_prefix(tok, "save") == 1 or __has_prefix(tok, "t") == 1 or __has_prefix(tok, "a") == 1 {
    return string.format("%{}", [tok])
  };
  string.format("%{}", [tok])
};

let __is_binop = lmb (let op<str>)<int> {
  if op == "add" or op == "sub" or op == "mul" or op == "div" or op == "mod"
     or op == "and" or op == "or" or op == "xor" or op == "shl" or op == "shr"
     or op == "eq" or op == "ne" or op == "lt" or op == "le" or op == "gt" or op == "ge"
     or op == "is" or op == "not_is" or op == "in" or op == "not_in"
     or op == "at" or op == "iter_at" { return 1 };
  0
};

let __is_unop = lmb (let op<str>)<int> {
  if op == "neg" or op == "negate" or op == "bitnot" or op == "not"
     or op == "norm" or op == "iter_len" or op == "wire_data"
     or op == "wire_head" or op == "wire_len" or op == "wire_pop"
     or op == "opt_val" or op == "arr_new" or op == "rec_new" { return 1 };
  0
};

;; 从 toks[pos..] 解析并展平一个子表达式，发射前置指令到 out，返回 record[val:str, next:int]。
let __flatten_expr = lmb (
  let st<record[str_map:map<str,str>, str_list:vec<record[sym:str, raw:str]>, ftmp:int]>,
  let toks<arr<str>>,
  let pos<int>,
  let end_pos<int>,
  let out<vec<str>>
)<record[val:str, next:int]> {
  if pos >= end_pos { return record[ val: "null", next: pos ] };
  let tok = array.at(toks, pos);

  if tok == "int" and pos + 1 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("const.i64 {} {}", [dst, array.at(toks, pos + 1)]));
    return record[ val: dst, next: pos + 2 ]
  };
  if tok == "float" and pos + 1 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("const.f64 {} {}", [dst, array.at(toks, pos + 1)]));
    return record[ val: dst, next: pos + 2 ]
  };
  if tok == "str" and pos + 1 < end_pos {
    let raw_lit = array.at(toks, pos + 1);
    var inner = raw_lit;
    if array.len(raw_lit) >= 2 and string.byte_at(raw_lit, 0) == 34 {
      inner = string.slice(raw_lit, 1, array.len(raw_lit) - 1)
    };
    let ssym = __intern_str(st, __unescape_str(inner));
    let dst = __next_ftmp(st);
    vec.push(out, string.format("const.str {} {}", [dst, ssym]));
    return record[ val: dst, next: pos + 2 ]
  };
  if tok == "null" {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("const.null {}", [dst]));
    return record[ val: dst, next: pos + 1 ]
  };
  if tok == "p" and pos + 1 < end_pos {
    return record[ val: string.format("%p{}", [array.at(toks, pos + 1)]), next: pos + 2 ]
  };
  if tok == "argv" and pos + 1 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("argv_get {} {}", [dst, array.at(toks, pos + 1)]));
    return record[ val: dst, next: pos + 2 ]
  };
  if tok == "mod" and pos + 1 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("load_global {} @nb_mod_{}", [dst, array.at(toks, pos + 1)]));
    return record[ val: dst, next: pos + 2 ]
  };
  if tok == "slot_get" and pos + 2 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("slot_get {} {} {}", [dst, array.at(toks, pos + 1), array.at(toks, pos + 2)]));
    return record[ val: dst, next: pos + 3 ]
  };
  if tok == "rec_at" and pos + 2 < end_pos {
    let r = __flatten_expr(st, toks, pos + 1, end_pos, out);
    let idx = array.at(toks, r.next);
    let dst = __next_ftmp(st);
    vec.push(out, string.format("rec_at {} {} {}", [dst, r.val, idx]));
    return record[ val: dst, next: r.next + 1 ]
  };
  if tok == "field" and pos + 2 < end_pos {
    let r = __flatten_expr(st, toks, pos + 1, end_pos, out);
    var fname = array.at(toks, r.next);
    if array.len(fname) >= 2 and string.byte_at(fname, 0) == 34 {
      fname = string.slice(fname, 1, array.len(fname) - 1)
    };
    let dst = __next_ftmp(st);
    vec.push(out, string.format("field {} {} {}", [dst, r.val, fname]));
    return record[ val: dst, next: r.next + 1 ]
  };
  if tok == "cast" and pos + 2 < end_pos {
    let cty = array.at(toks, pos + 1);
    let r = __flatten_expr(st, toks, pos + 2, end_pos, out);
    let dst = __next_ftmp(st);
    vec.push(out, string.format("cast {} {} {}", [dst, cty, r.val]));
    return record[ val: dst, next: r.next ]
  };
  if tok == "closure" and pos + 2 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("closure {} @{} {}", [dst, array.at(toks, pos + 1), array.at(toks, pos + 2)]));
    return record[ val: dst, next: pos + 3 ]
  };
  if tok == "call" and pos + 3 < end_pos {
    let cal = __flatten_expr(st, toks, pos + 1, end_pos, out);
    let av = array.at(toks, cal.next);
    let ac = array.at(toks, cal.next + 1);
    let dst = __next_ftmp(st);
    vec.push(out, string.format("call {} {} {} {}", [dst, cal.val, __norm_op(av), ac]));
    return record[ val: dst, next: cal.next + 2 ]
  };
  if tok == "tcall" and pos + 2 < end_pos {
    let dst = __next_ftmp(st);
    vec.push(out, string.format("tcall {} @{} {}", [dst, array.at(toks, pos + 1), array.at(toks, pos + 2)]));
    return record[ val: dst, next: pos + 3 ]
  };
  if (tok == "rcall" or tok == "dcall") and pos + 1 < end_pos {
    let fnm = array.at(toks, pos + 1);
    let args<vec<str>> = vec.new();
    var p = pos + 2;
    while p < end_pos {
      let a = __flatten_expr(st, toks, p, end_pos, out);
      vec.push(args, a.val);
      p = a.next
    };
    let dst = __next_ftmp(st);
    if vec.len(args) == 0 {
      vec.push(out, string.format("{} {} @{} 0", [tok, dst, fnm]))
    } else {
      vec.push(out, string.format("{} {} @{} {} {}", [tok, dst, fnm, vec.len(args), string.join(vec.to_array(args), " ")]))
    };
    return record[ val: dst, next: end_pos ]
  };
  if tok == "set_at" and pos + 3 < end_pos {
    let a = __flatten_expr(st, toks, pos + 1, end_pos, out);
    let idx = __flatten_expr(st, toks, a.next, end_pos, out);
    let v = __flatten_expr(st, toks, idx.next, end_pos, out);
    let dst = __next_ftmp(st);
    vec.push(out, string.format("set_at {} {} {} {}", [dst, a.val, idx.val, v.val]));
    return record[ val: dst, next: v.next ]
  };
  if __is_binop(tok) == 1 and pos + 2 < end_pos {
    let a = __flatten_expr(st, toks, pos + 1, end_pos, out);
    let b = __flatten_expr(st, toks, a.next, end_pos, out);
    let dst = __next_ftmp(st);
    vec.push(out, string.format("{} {} {} {}", [tok, dst, a.val, b.val]));
    return record[ val: dst, next: b.next ]
  };
  if __is_unop(tok) == 1 and pos + 1 < end_pos {
    if tok == "arr_new" or tok == "rec_new" {
      let dst = __next_ftmp(st);
      vec.push(out, string.format("{} {} {}", [tok, dst, array.at(toks, pos + 1)]));
      return record[ val: dst, next: pos + 2 ]
    };
    let a = __flatten_expr(st, toks, pos + 1, end_pos, out);
    let dst = __next_ftmp(st);
    vec.push(out, string.format("{} {} {}", [tok, dst, a.val]));
    return record[ val: dst, next: a.next ]
  };
  record[ val: __norm_op(tok), next: pos + 1 ]
};

;; 把单条旧 IR 语句展平为 0..N 条纯空格 NBIR 指令。
let __emit_flat_stmt = lmb (
  let st<record[str_map:map<str,str>, str_list:vec<record[sym:str, raw:str]>, ftmp:int]>,
  let line<str>,
  let out<vec<str>>
)<null> {
  if line == "" or line == "(void)env" or line == "(void)argv" or line == "(void)cur" {
    return null
  };
  let toks = __lex_ir_line(line);
  let n = array.len(toks);
  if n == 0 { return null };
  let t0 = array.at(toks, 0);

  ;; 丢弃纯噪声 drop 行
  if t0 == "drop" { return null };

  ;; 标签：L0: -> label L0
  if __has_suffix(t0, ":") == 1 {
    vec.push(out, string.format("label {}", [string.slice(t0, 0, array.len(t0) - 1)]));
    return null
  };

  ;; 无条件跳转：goto L0 -> jmp L0
  if t0 == "goto" and n >= 2 {
    vec.push(out, string.format("jmp {}", [array.at(toks, 1)]));
    return null
  };

  ;; 直接透传的简单语句
  if t0 == "here" or t0 == "arity" or t0 == "scope_new" or t0 == "scope_stack"
     or t0 == "local_reset" {
    vec.push(out, string.join(toks, " "));
    return null
  };

  ;; 条件跳转：br_false <expr> L0 / br_true <expr> L0
  if (t0 == "br_false" or t0 == "br_true") and n >= 3 {
    let lbl = array.at(toks, n - 1);
    let cond = __flatten_expr(st, toks, 1, n - 1, out);
    vec.push(out, string.format("{} {} {}", [t0, cond.val, lbl]));
    return null
  };

  ;; 循环比较跳转：br_ge / br_le / br_opt_none
  if t0 == "br_ge" and n >= 4 {
    vec.push(out, string.format("br_ge {} {} {}", [__norm_op(array.at(toks, 1)), __norm_op(array.at(toks, 2)), array.at(toks, 3)]));
    return null
  };
  if t0 == "br_le" and n >= 4 {
    vec.push(out, string.format("br_le {} {} {}", [__norm_op(array.at(toks, 1)), array.at(toks, 2), array.at(toks, 3)]));
    return null
  };
  if t0 == "br_opt_none" and n >= 3 {
    vec.push(out, string.format("br_opt_none {} {}", [__norm_op(array.at(toks, 1)), array.at(toks, 2)]));
    return null
  };

  ;; 返回：ret raw fn_0 -> ret_raw @fn_0；ret <expr> -> ret <v>
  if t0 == "ret" {
    if n >= 3 and array.at(toks, 1) == "raw" {
      vec.push(out, string.format("ret_raw @{}", [array.at(toks, 2)]));
      return null
    };
    if n == 1 {
      vec.push(out, "ret null");
      return null
    };
    let rv = __flatten_expr(st, toks, 1, n, out);
    vec.push(out, string.format("ret {}", [rv.val]));
    return null
  };

  ;; slot_set depth idx <expr>
  if t0 == "slot_set" and n >= 4 {
    let v = __flatten_expr(st, toks, 3, n, out);
    vec.push(out, string.format("slot_set {} {} {}", [array.at(toks, 1), array.at(toks, 2), v.val]));
    return null
  };

  ;; rec_set <rec> <field> <expr>
  if t0 == "rec_set" and n >= 4 {
    let r = __flatten_expr(st, toks, 1, n, out);
    var fnm = array.at(toks, r.next);
    if array.len(fnm) >= 2 and string.byte_at(fnm, 0) == 34 {
      fnm = string.slice(fnm, 1, array.len(fnm) - 1)
    };
    let v = __flatten_expr(st, toks, r.next + 1, n, out);
    vec.push(out, string.format("set_field {} {} {}", [r.val, fnm, v.val]));
    return null
  };

  ;; vec_push / wire_push
  if (t0 == "vec_push" or t0 == "wire_push") and n >= 3 {
    let a = __flatten_expr(st, toks, 1, n, out);
    let b = __flatten_expr(st, toks, a.next, n, out);
    vec.push(out, string.format("{} {} {}", [t0, a.val, b.val]));
    return null
  };

  ;; t2 rec_put 0 <expr> / t2 arr_put 0 <expr>
  if n >= 4 and (array.at(toks, 1) == "rec_put" or array.at(toks, 1) == "arr_put") {
    let v = __flatten_expr(st, toks, 3, n, out);
    vec.push(out, string.format("{} {} {} {}", [array.at(toks, 1), __norm_op(t0), array.at(toks, 2), v.val]));
    return null
  };

  ;; 实参数组写入：a0[0] = <expr> -> argv_set %a0 0 <v>
  if n >= 3 and array.at(toks, 1) == "=" and __has_suffix(t0, "]") == 1 {
    let lb = string.find(t0, "[", 0);
    if lb > 0 {
      let aname = string.slice(t0, 0, lb);
      let idx = string.slice(t0, lb + 1, array.len(t0) - 1);
      let v = __flatten_expr(st, toks, 2, n, out);
      vec.push(out, string.format("argv_set %{} {} {}", [aname, idx, v.val]));
      return null
    }
  };

  ;; 普通赋值：lhs = <expr>
  if n >= 3 and array.at(toks, 1) == "=" {
    let v = __flatten_expr(st, toks, 2, n, out);
    if __has_prefix(t0, "nb_mod_") == 1 or __has_prefix(t0, "nbx_g_") == 1 {
      vec.push(out, string.format("store_global @{} {}", [t0, v.val]))
    } else {
      vec.push(out, string.format("mov {} {}", [__norm_op(t0), v.val]))
    };
    return null
  };

  ;; 兜底（去掉可能残留的引号）
  vec.push(out, string.join(toks, " "));
  null
};

let __parse_func_header = lmb (let fn_name<str>)<str> {
  if __has_prefix(fn_name, "raw:") == 1 {
    let parts = string.split(fn_name, ":");
    let rty = __ty_from_code(array.at(parts, 1));
    let cname = array.at(parts, 2);
    let sig = array.at(parts, 3);
    if array.len(sig) == 0 {
      return string.format("func @{} {} 0", [cname, rty])
    };
    let ps = string.split(sig, ",");
    let ptoks<vec<str>> = vec.new();
    var i = 0;
    while i < array.len(ps) {
      vec.push(ptoks, string.format("%p{} {}", [i, __ty_from_code(array.at(ps, i))]));
      i = i + 1
    };
    return string.format("func @{} {} {} {}", [cname, rty, array.len(ps), string.join(vec.to_array(ptoks), " ")])
  };
  if __has_prefix(fn_name, "fn_") == 1 {
    return string.format("func @{} val 3 %p0 ptr %p1 ptr %p2 i64", [fn_name])
  };
  string.format("func @{} val 0", [fn_name])
};

let __emit_func = lmb (
  let st<record[str_map:map<str,str>, str_list:vec<record[sym:str, raw:str]>, ftmp:int]>,
  let fn<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>
)<str> {
  st.ftmp = 0;
  let body<vec<str>> = vec.new();
  var i = 0;
  while i < array.len(fn.ir) {
    __emit_flat_stmt(st, array.at(fn.ir, i), body);
    i = i + 1
  };
  let out<vec<str>> = vec.new();
  vec.push(out, __parse_func_header(fn.name));
  vec.push(out, string.format("temps {} {}", [fn.temps, st.ftmp]));
  if array.len(fn.argv) == 0 {
    vec.push(out, "argv 0")
  } else {
    let atoks<vec<str>> = vec.new();
    var ai = 0;
    while ai < array.len(fn.argv) {
      let sl = array.at(fn.argv, ai);
      vec.push(atoks, string.format("%{} {}", [sl.name, sl.size]));
      ai = ai + 1
    };
    vec.push(out, string.format("argv {} {}", [array.len(fn.argv), string.join(vec.to_array(atoks), " ")]))
  };
  var bi = 0;
  while bi < vec.len(body) {
    vec.push(out, vec.get(body, bi));
    bi = bi + 1
  };
  vec.push(out, "end");
  string.join(vec.to_array(out), "\n")
};

let generate_nbir = lmb (
  let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>,
  let lowered<arr<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>>
)<str> {
  let st = record[
    str_map: map.new(),
    str_list: vec.new(),
    ftmp: 0,
  ];

  ;; 先把所有函数展平，过程中顺带收集全部字符串常量到 st.str_list。
  let fn_blocks<vec<str>> = vec.new();
  var m = 0;
  while m < array.len(lowered) {
    let mod = array.at(lowered, m);
    let fns = __sorted_fns(mod.fns);
    var fi = 0;
    while fi < array.len(fns) {
      vec.push(fn_blocks, __emit_func(st, array.at(fns, fi)));
      fi = fi + 1
    };
    vec.push(fn_blocks, __emit_func(st, mod.init));
    m = m + 1
  };

  let out<vec<str>> = vec.new();
  vec.push(out, "nbir 1");

  ;; 1. 文件表（按 file_id 排序）
  let fnames = array.filled(array.len(order), "");
  var oi = 0;
  while oi < array.len(order) {
    let info = array.at(order, oi);
    array.set_at(fnames, info.file_id, info.name);
    oi = oi + 1
  };
  vec.push(out, string.format("files {}", [array.len(fnames)]));
  var fi2 = 0;
  while fi2 < array.len(fnames) {
    vec.push(out, string.format("file {} {}", [fi2, array.at(fnames, fi2)]));
    fi2 = fi2 + 1
  };

  ;; 2. 字符串常量池（长度 + hex，零空格零转义）
  vec.push(out, string.format("strings {}", [vec.len(st.str_list)]));
  var si = 0;
  while si < vec.len(st.str_list) {
    let se = vec.get(st.str_list, si);
    let blen = array.len(se.raw);
    let h = if blen == 0 { "-" } else { bytes.to_hex(se.raw) };
    vec.push(out, string.format("str {} {} {}", [se.sym, blen, h]));
    si = si + 1
  };

  ;; 3. 全局 NbVal 槽（全部进入 GC 根表）
  let globs<vec<str>> = vec.new();
  m = 0;
  while m < array.len(lowered) {
    let mod = array.at(lowered, m);
    vec.push(globs, string.format("@nb_mod_{}", [mod.mangled]));
    var gi = 0;
    while gi < array.len(mod.global_names) {
      vec.push(globs, string.format("@{}", [array.at(mod.global_names, gi)]));
      gi = gi + 1
    };
    m = m + 1
  };
  vec.push(out, string.format("globals {}", [vec.len(globs)]));
  var gi2 = 0;
  while gi2 < vec.len(globs) {
    vec.push(out, string.format("global {}", [vec.get(globs, gi2)]));
    gi2 = gi2 + 1
  };

  ;; 4. 入口模块与 init 序列
  var entry_mangled = "";
  oi = 0;
  while oi < array.len(order) {
    let info = array.at(order, oi);
    var ei = 0;
    while ei < array.len(info.exports) {
      if array.at(info.exports, ei) == "main" {
        entry_mangled = array.at(lowered, oi).mangled
      };
      ei = ei + 1
    };
    oi = oi + 1
  };
  let inits<vec<str>> = vec.new();
  m = 0;
  while m < array.len(lowered) {
    vec.push(inits, string.format("@{}", [array.at(lowered, m).init.name]));
    m = m + 1
  };
  vec.push(out, string.format("entry @nb_mod_{} {} {}", [entry_mangled, vec.len(inits), string.join(vec.to_array(inits), " ")]));

  ;; 5. 函数段
  vec.push(out, string.format("funcs {}", [vec.len(fn_blocks)]));
  var fb = 0;
  while fb < vec.len(fn_blocks) {
    vec.push(out, vec.get(fn_blocks, fb));
    fb = fb + 1
  };

  string.format("{}\n", [string.join(vec.to_array(out), "\n")])
};

export generate_nbir;
