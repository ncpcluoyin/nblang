;; stage1/typecheck.mud — 整程序类型推断（spec/11-types.md，T2a：只推断）
;;
;; 输入：modules.resolve 排好的模块数组（依赖在前；每个 info 有 name / ast /
;;       exports）。输出：record[ errors: [str], counts: record[...], ... ]。
;;
;; 这一阶段**只推断、不拒绝**（T2a）：错误记进 errors 供调试/统计，调用方
;; （nblc）在 NBLANG_TYPES 环境变量打开时打印摘要，不改变编译行为。诊断
;; （把 errors 变成编译错误）是下一步 T2b。
;;
;; 类型表示：所有类型都是 nodes 里的一条记录，id 是下标：
;;   kind ∈ { int, float, str, null, handle, unknown, var, arr, fn, rec }
;;   var: a = 绑定的类型 id（-1 未绑定）, b = 允许的 kind 位掩码（0=任意）
;;   arr: a = 元素类型 id
;;   fn:  a = 返回类型 id, b = rest 标志, xs = 参数类型 id 数组
;;   rec: xs = 字段类型 id 数组, ys = 字段名数组（一一对应，构造顺序）
;; 固定 id 0..5：int float str null handle unknown。
;;
;; 单态 + 保守：解不回具体类型的槽位保持 var / unknown；重载（+ 等）用
;; 延迟规则（rules）在全部模块扫完后回填结果类型；不在 T2a 做类型收窄。

let io     = import("std/core/io");
let ast = import("ast");
let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");
let map    = import("std/core/map");

;; 隐式泛型类型变量缓存（键：模块名:类型名）
let __tvar_cache<map<str,int>> = map.new();
let __alias_cache<map<str,int>> = map.new();
let __const_cache<map<str,int>> = map.new();
let __galias_cache<map<str,record[params:arr<str>, body:NodeType, bounds:arr<arr<NodeType>>]>> = map.new();
let __galias_inst<map<str,int>> = map.new();
let __newtype_cache<map<str,int>> = map.new();
let __concept_mask<map<str,int>> = map.new();
let __gnew_cache<map<str,record[params:arr<str>, body:NodeType, bounds:arr<arr<NodeType>>]>> = map.new();
let __gnew_inst<map<str,int>> = map.new();
let __genum_cache<map<str,record[params:arr<str>, variants:arr<record[name:str, tag:int, fields:arr<record[name:str, type:NodeType]>, line:int, col:int]>, bounds:arr<arr<NodeType>>]>> = map.new();
let __genum_inst<map<str,int>> = map.new();
let __tparam_cache<map<str,map<str,int>>> = map.new();
let __tparam_active<vec<map<str,int>>> = vec.new();
var __fn_generics<map<str,arr<int>>> = map.new();
let __hard_seen<map<str,int>> = map.new();
var __cur_gen_stack<vec<str>> = vec.new();
let __gen_names<map<str,arr<str>>> = map.new();
let __trait_decls<map<str,arr<record[name:str, type:NodeType, line:int, col:int]>>> = map.new();
let __trait_params<map<str,arr<str>>> = map.new();
let __trait_impls<map<str,map<str,int>>> = map.new();
let __trait_gen_impls<vec<record[trait_name:str, pat_head:str, tier:int, key_suffix:str, arg_types:arr<NodeType>, t_params:arr<str>, t_bounds:arr<arr<str>>, impl_map:map<str,int>]>> = vec.new();
let __trait_method_index<map<str,arr<str>>> = map.new();
let __tvar_traits<map<str,arr<str>>> = map.new();
var __impl_self_tid = -1;

let __trait_str_in = lmb (let xs<arr<str>>, let s<str>)<int> {
  var i = 0;
  while i < array.len(xs) {
    if array.at(xs, i) == s { return 1 };
    i = i + 1
  };
  0
};

let __impl_is_tvar = lmb (let ty<NodeType>, let explicit_params<arr<str>>)<int> {
  if array.len(ty.args) > 0 or array.len(ty.fields) > 0 { return 0 };
  if __trait_str_in(explicit_params, ty.name) == 1 { return 1 };
  let nm = ty.name;
  if nm == "int" or nm == "float" or nm == "str" or nm == "null" or nm == "handle"
     or nm == "arr" or nm == "vec" or nm == "map" or nm == "Option"
     or nm == "fn" or nm == "record" {
    return 0
  };
  if map.has(__alias_cache, nm) == 1 { return 0 };
  if map.has(__galias_cache, nm) == 1 { return 0 };
  if map.has(__genum_cache, nm) == 1 { return 0 };
  if map.has(__gnew_cache, nm) == 1 { return 0 };
  if map.has(__newtype_cache, nm) == 1 { return 0 };
  if map.has(__concept_mask, nm) == 1 { return 0 };
  if map.has(__trait_decls, nm) == 1 { return 0 };
  if array.len(nm) == 1 {
    let b0 = string.byte_at(nm, 0);
    if b0 >= 65 and b0 <= 90 { return 1 }
  };
  0
};

let __impl_collect_tvars = lmb (let ty<NodeType>, let explicit_params<arr<str>>, let out<vec<str>>)<null> {
  if __impl_is_tvar(ty, explicit_params) == 1 {
    var seen = 0;
    var i = 0;
    while i < vec.len(out) {
      if vec.get(out, i) == ty.name { seen = 1; break };
      i = i + 1
    };
    if seen == 0 { vec.push(out, ty.name) };
    return null
  };
  var ai = 0;
  while ai < array.len(ty.args) {
    __impl_collect_tvars(array.at(ty.args, ai), explicit_params, out);
    ai = ai + 1
  };
  null
};

let __impl_pat_head = lmb (let nm<str>)<str> {
  if nm == "Option" { return "option" };
  nm
};

let __impl_pat_str = lmb (let ty<NodeType>, let explicit_params<arr<str>>)<str> {
  if __impl_is_tvar(ty, explicit_params) == 1 { return ty.name };
  if array.len(ty.args) == 0 { return ty.name };
  let parts<vec<str>> = vec.new();
  var i = 0;
  while i < array.len(ty.args) {
    vec.push(parts, __impl_pat_str(array.at(ty.args, i), explicit_params));
    i = i + 1
  };
  string.format("{}<{}>", [__impl_pat_head(ty.name), string.join(vec.to_array(parts), ",")])
};

let __impl_type_head = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>, let tnm<str>)<str> {
  let r = __resolve(st, tid);
  let n = vec.get(st.nodes, r);
  if n.kind == K_OPTION { return "option" };
  if n.kind == K_ARR { return "arr" };
  if n.kind == K_REC and array.len(n.ys) == 2
     and array.at(n.ys, 0) == "blocks" and array.at(n.ys, 1) == "size" {
    return "vec"
  };
  if n.kind == K_REC and array.len(n.ys) == 3
     and array.at(n.ys, 0) == "buf" and array.at(n.ys, 1) == "head"
     and array.at(n.ys, 2) == "len" {
    return "Wire"
  };
  var li = 0;
  let ln_tnm = array.len(tnm);
  while li < ln_tnm {
    if string.byte_at(tnm, li) == 60 {
      if li > 0 { return string.slice(tnm, 0, li) };
      return ""
    };
    li = li + 1
  };
  ""
};

let __impl_type_args = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>)<arr<int>> {
  let r = __resolve(st, tid);
  let n = vec.get(st.nodes, r);
  if n.kind == K_OPTION or n.kind == K_ARR { return [n.a] };
  if n.kind == K_REC and array.len(n.ys) == 2
     and array.at(n.ys, 0) == "blocks" and array.at(n.ys, 1) == "size" {
    let b0 = vec.get(st.nodes, __resolve(st, array.at(n.xs, 0)));
    if b0.kind == K_ARR {
      let b1 = vec.get(st.nodes, __resolve(st, b0.a));
      if b1.kind == K_ARR { return [b1.a] }
    }
  };
  if n.kind == K_REC and array.len(n.ys) == 3
     and array.at(n.ys, 0) == "buf" and array.at(n.ys, 1) == "head"
     and array.at(n.ys, 2) == "len" {
    let bn = vec.get(st.nodes, __resolve(st, array.at(n.xs, 0)));
    if bn.kind == K_ARR { return [bn.a] }
  };
  []
};

let __find_trait_impl_d = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tr_name<str>, let tid<int>, let depth<int>)<record[ok:int, ambig:int, imp:map<str,int>, key_suffix:str]> {
  let empty_m<map<str,int>> = map.new();
  if depth > 8 { return record[ok: 0, ambig: 0, imp: empty_m, key_suffix: ""] };
  let tnm = __type_name(st, tid, 0);
  if tnm != "" {
    let exact_key = string.format("{}:{}", [tr_name, tnm]);
    if map.has(__trait_impls, exact_key) == 1 {
      return record[ok: 1, ambig: 0, imp: map.get(__trait_impls, exact_key), key_suffix: tnm]
    }
  };
  let head = __impl_type_head(st, tid, tnm);
  let targs = __impl_type_args(st, tid);
  if head != "" {
    var hit_cnt = 0;
    var hit_imp<map<str,int>> = empty_m;
    var hit_key = "";
    var gi = 0;
    while gi < vec.len(__trait_gen_impls) {
      let ge = vec.get(__trait_gen_impls, gi);
      if ge.trait_name == tr_name and ge.tier == 2 and ge.pat_head == head {
        var ok_bounds = 1;
        if array.len(ge.t_params) > 0 and array.len(ge.arg_types) == array.len(targs) {
          var ai = 0;
          while ai < array.len(ge.arg_types) and ok_bounds == 1 {
            let pat_a = array.at(ge.arg_types, ai);
            var pi = 0;
            while pi < array.len(ge.t_params) and ok_bounds == 1 {
              if array.at(ge.t_params, pi) == pat_a.name {
                let reqs = array.at(ge.t_bounds, pi);
                var bi = 0;
                while bi < array.len(reqs) and ok_bounds == 1 {
                  let req_tr = array.at(reqs, bi);
                  let sub = __find_trait_impl_d(st, req_tr, array.at(targs, ai), depth + 1);
                  if sub.ok == 0 { ok_bounds = 0 };
                  bi = bi + 1
                }
              };
              pi = pi + 1
            };
            ai = ai + 1
          }
        };
        if ok_bounds == 1 {
          hit_cnt = hit_cnt + 1;
          hit_imp = ge.impl_map;
          hit_key = ge.key_suffix
        }
      };
      gi = gi + 1
    };
    if hit_cnt == 1 { return record[ok: 1, ambig: 0, imp: hit_imp, key_suffix: hit_key] };
    if hit_cnt > 1 { return record[ok: 0, ambig: 1, imp: empty_m, key_suffix: ""] }
  };
  var hit1 = 0;
  var hit1_imp<map<str,int>> = empty_m;
  var hit1_key = "";
  var gi1 = 0;
  while gi1 < vec.len(__trait_gen_impls) {
    let ge = vec.get(__trait_gen_impls, gi1);
    if ge.trait_name == tr_name and ge.tier == 1 {
      var ok1 = 1;
      var pi1 = 0;
      while pi1 < array.len(ge.t_params) and ok1 == 1 {
        let reqs = array.at(ge.t_bounds, pi1);
        var bi1 = 0;
        while bi1 < array.len(reqs) and ok1 == 1 {
          let req_tr = array.at(reqs, bi1);
          let sub1 = __find_trait_impl_d(st, req_tr, tid, depth + 1);
          if sub1.ok == 0 { ok1 = 0 };
          bi1 = bi1 + 1
        };
        pi1 = pi1 + 1
      };
      if ok1 == 1 {
        hit1 = hit1 + 1;
        hit1_imp = ge.impl_map;
        hit1_key = ge.key_suffix
      }
    };
    gi1 = gi1 + 1
  };
  if hit1 == 1 { return record[ok: 1, ambig: 0, imp: hit1_imp, key_suffix: hit1_key] };
  if hit1 > 1 { return record[ok: 0, ambig: 1, imp: empty_m, key_suffix: ""] };
  record[ok: 0, ambig: 0, imp: empty_m, key_suffix: ""]
};

;; 常量类型 id
let T_INT = 0;
let T_FLOAT = 1;
let T_STR = 2;
let T_NULL = 3;
let T_HANDLE = 4;
let T_UNKNOWN = 5;

;; kind 位掩码（变量约束用）
let B_INT = 1;
let B_FLOAT = 2;
let B_STR = 4;
let B_NULL = 8;
let B_HANDLE = 16;
let B_ARR = 32;
let B_REC = 64;
let B_FN = 128;
let B_OPTION = 256;
let B_NUM = 3;          ;; B_INT | B_FLOAT

;; 类型节点 kind 的整数编码（避免热路径字符串比较）
let K_VAR = 0;
let K_UNKNOWN = 1;
let K_INT = 2;
let K_FLOAT = 3;
let K_STR = 4;
let K_NULL = 5;
let K_HANDLE = 6;
let K_REC = 7;
let K_ARR = 8;
let K_OPTION = 9;
let K_FN = 10;
let K_NULLABLE = 11;
let K_ENUM = 12;
let K_NEWTYPE = 13;
let __tk_name = lmb (let k<int>)<str> {
  if k == K_VAR { return "var" };
  if k == K_UNKNOWN { return "unknown" };
  if k == K_INT { return "int" };
  if k == K_FLOAT { return "float" };
  if k == K_STR { return "str" };
  if k == K_NULL { return "null" };
  if k == K_HANDLE { return "handle" };
  if k == K_REC { return "rec" };
  if k == K_ARR { return "arr" };
  if k == K_OPTION { return "option" };
  if k == K_FN { return "fn" };
  if k == K_NULLABLE { return "nullable" };
  if k == K_ENUM { return "enum" };
  if k == K_NEWTYPE { return "newtype" };
  "unknown"
};

;; ── 类型节点 ──────────────────────────────────────────────────────────

let __new_node = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let kind<int>, let a<int>, let b<int>, let xs<arr<int>>, let ys<arr<str>>)<int> {
  vec.push(st.nodes, record[ kind: kind, a: a, b: b, xs: xs, ys: ys,
                             strict: 0, allowed: [], poly: 0 ]);
  vec.len(st.nodes) - 1
};

let __state = lmb ()<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]> {
  let st = record[ nodes: vec.new(), errors: vec.new(), hard: vec.new(),
                   strict: 0, strict_all: 0,
                   mod_mismatches: 0, mod_has_ann: 0,
                   map_mod_tid: -1, record_mod_tid: -1,
                   array_mod_tid: -1, type_mod_tid: -1,
                   string_mod_tid: -1, vec_mod_tid: -1,
                   io_mod_tid: -1, fs_mod_tid: -1, gc_mod_tid: -1,
                   option_mod_tid: -1,
                   fn_pos: map.new(), calls: vec.new(), auto_types: map.new(),
                   checks: vec.new(), rules: vec.new(), mod_ranges: vec.new(),
                   mods: map.new(), mod_name: "", sigs: map.new(),
                   fmap: map.new(), pending_fields: vec.new(),
                   stats: record[ exprs: 0, binds: 0, calls: 0, fields: 0,
                                  lams: 0, unknowns: 0, mismatches: 0 ] ];
  ;; 0..5 固定顺序，必须与常量 id 对齐。
  __new_node(st, K_INT, 0, 0, [], []);
  __new_node(st, K_FLOAT, 0, 0, [], []);
  __new_node(st, K_STR, 0, 0, [], []);
  __new_node(st, K_NULL, 0, 0, [], []);
  __new_node(st, K_HANDLE, 0, 0, [], []);
  __new_node(st, K_UNKNOWN, 0, 0, [], []);
  st
};

let __resolve = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let id<int>)<int> {
  var cur = id;
  var guard = 0;
  while guard < 10000 {
    let n = vec.get(st.nodes, cur);
    if n.kind == K_VAR and n.a >= 0 {
      cur = n.a;
      guard = guard + 1
    } else {
      return cur
    }
  };
  cur
};

let __kind = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let id<int>)<int> {
  let nd<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]> = vec.get(st.nodes, __resolve(st, id));
  nd.kind
};

let __node = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let id<int>)<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]> {
  let nd<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]> = vec.get(st.nodes, __resolve(st, id));
  nd
};

let __var = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<int> {
  __new_node(st, K_VAR, -1, 0, [], [])
};

let __poly_var = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<int> {
  let id = __var(st);
  let nd = vec.get(st.nodes, id);
  nd.poly = 1;
  id
};

let __arr = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let elem<int>)<int> {
  __new_node(st, K_ARR, elem, 0, [], [])
};

let __option = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let elem<int>)<int> {
  __new_node(st, K_OPTION, elem, 0, [], [])
};

let __fn = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let params<arr<int>>, let ret<int>, let rest<int>)<int> {
  __new_node(st, K_FN, ret, rest, params, [])
};

let __rec = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let names<arr<str>>, let types<arr<int>>)<int> {
  __new_node(st, K_REC, -1, 0, types, names)
};

let __nullable = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let inner<int>)<int> {
  __new_node(st, K_NULLABLE, inner, 0, [], [])
};

let __register_enum = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let s<record[k:int, line:int, col:int, name:str, variants:arr<record[name:str, tag:int, fields:arr<record[name:str, type:NodeType]>, line:int, col:int]>]>)<null> {
  let vars = s.variants;
  let xs<vec<int>> = vec.new();
  let ys<vec<str>> = vec.new();
  let eid = __new_node(st, K_ENUM, 0, 0, [], []);
  map.put(__alias_cache, s.name, eid);
  var vi = 0;
  while vi < array.len(vars) {
    let vr = array.at(vars, vi);
    let fields = vr.fields;
    let names<vec<str>> = vec.new();
    let types<vec<int>> = vec.new();
    vec.push(names, "k");
    vec.push(types, T_INT);
    var fi = 0;
    while fi < array.len(fields) {
      let ff = array.at(fields, fi);
      vec.push(names, ff.name);
      vec.push(types, __ann_type(st, ff.type));
      fi = fi + 1
    };
    let rid = __rec(st, vec.to_array(names), vec.to_array(types));
    let rn = vec.get(st.nodes, rid);
    rn.a = vr.tag;
    vec.push(xs, rid);
    vec.push(ys, vr.name);
    vi = vi + 1
  };
  let en = vec.get(st.nodes, eid);
  en.xs = vec.to_array(xs);
  en.ys = vec.to_array(ys);
  null
};

let __enum_find_tag = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let en<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, let tag<int>)<int> {
  let xs = en.xs;
  var i = 0;
  while i < array.len(xs) {
    let rid = __resolve(st, array.at(xs, i));
    let rn = vec.get(st.nodes, rid);
    if rn.kind == K_REC and rn.a == tag { return rid };
    i = i + 1
  };
  -1
};

let __module_path_of = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let ctx<record[scopes:vec<map<str,int>>, ret:int]>, let name<str>)<str> {
  let tid = __lookup(ctx, name);
  if tid < 0 { return "" };
  let r = __resolve(st, tid);
  let ks = map.keys(st.mods);
  var i = 0;
  while i < array.len(ks) {
    let p = array.at(ks, i);
    if map.has(st.mods, p) == 1 {
      let mt = map.get(st.mods, p);
      if __resolve(st, mt) == r { return p }
    };
    i = i + 1
  };
  ""
};

let __const_int = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let expr<Node>)<int> {
  if expr.k == ast.K_INT { return expr.val };
  if expr.k == ast.K_FIELD {
    let recv = expr.recv;
    if recv.k == ast.K_SYM {
      let mp = __module_path_of(st, ctx, recv.name);
      if mp != "" {
        let key = string.format("{}:{}", [mp, expr.name]);
        if map.has(__const_cache, key) == 1 { return map.get(__const_cache, key) }
      }
    }
  };
  if expr.k == ast.K_SYM {
    let key = string.format("{}:{}", [st.mod_name, expr.name]);
    if map.has(__const_cache, key) == 1 { return map.get(__const_cache, key) }
  };
  -1
};

let __rec_exact_compat = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let a<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, let b<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, let depth<int>)<int> {
  if array.len(a.xs) != array.len(b.xs) { return 0 };
  if array.len(a.ys) != array.len(b.ys) { return 0 };
  var i = 0;
  while i < array.len(a.xs) {
    if array.at(a.ys, i) != array.at(b.ys, i) { return 0 };
    if __compat(st, array.at(a.xs, i), array.at(b.xs, i), depth + 1) == 0 { return 0 };
    i = i + 1
  };
  1
};

let __enum_match_rec = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let en<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, let rid<int>, let depth<int>)<int> {
  let rr = __resolve(st, rid);
  let rn = vec.get(st.nodes, rr);
  if rn.kind != K_REC { return -1 };
  if rn.a >= 0 {
    let v = __enum_find_tag(st, en, rn.a);
    if v < 0 { return -1 };
    let vn = vec.get(st.nodes, v);
    if __rec_exact_compat(st, vn, rn, depth) == 1 { return v };
    return -1
  };
  let xs = en.xs;
  var found = -1;
  var count = 0;
  var i = 0;
  while i < array.len(xs) {
    let v = __resolve(st, array.at(xs, i));
    let vn = vec.get(st.nodes, v);
    if vn.kind == K_REC and __rec_exact_compat(st, vn, rn, depth) == 1 {
      found = v;
      count = count + 1
    };
    i = i + 1
  };
  if count == 1 { return found };
  -1
};

let __enum_union = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let ea<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, let eb<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>)<int> {
  let xs<vec<int>> = vec.new();
  let ys<vec<str>> = vec.new();
  var tags<map<str,int>> = map.new();
  var i = 0;
  while i < array.len(ea.xs) {
    let rid = __resolve(st, array.at(ea.xs, i));
    let rn = vec.get(st.nodes, rid);
    map.put(tags, string.format("{}", [rn.a]), rid);
    vec.push(xs, rid);
    vec.push(ys, array.at(ea.ys, i));
    i = i + 1
  };
  i = 0;
  while i < array.len(eb.xs) {
    let rid = __resolve(st, array.at(eb.xs, i));
    let rn = vec.get(st.nodes, rid);
    let key = string.format("{}", [rn.a]);
    if map.has(tags, key) == 0 {
      map.put(tags, key, rid);
      vec.push(xs, rid);
      vec.push(ys, array.at(eb.ys, i))
    };
    i = i + 1
  };
  __new_node(st, K_ENUM, 0, 0, vec.to_array(xs), vec.to_array(ys))
};

let __narrow_tids = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tids<arr<int>>)<int> {
  if array.len(tids) == 0 { return T_UNKNOWN };
  if array.len(tids) == 1 { return array.at(tids, 0) };
  let ys = array.filled(array.len(tids), "");
  __new_node(st, K_ENUM, 0, 0, tids, ys)
};

let __cond_narrow = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let c<Node>)<record[ok:int, name:str, then_t:arr<int>, else_ok:int, else_t:arr<int>]> {
  if c.k == ast.K_LOGICAL and c.op == "and" {
    let l = __cond_narrow(st, ctx, c.l);
    if l.ok == 0 {
      return record[ok:0, name:"", then_t:[], else_ok:0, else_t:[]]
    };
    let r = __cond_narrow(st, ctx, c.r);
    var then_t = l.then_t;
    if r.ok == 1 and r.name == l.name {
      let out<vec<int>> = vec.new();
      var i = 0;
      while i < array.len(l.then_t) {
        let x = array.at(l.then_t, i);
        var j = 0;
        while j < array.len(r.then_t) {
          if array.at(r.then_t, j) == x {
            vec.push(out, x);
            j = array.len(r.then_t)
          } else { j = j + 1 }
        };
        i = i + 1
      };
      then_t = vec.to_array(out)
    };
    return record[ok:1, name:l.name, then_t:then_t, else_ok:0, else_t:[]]
  };
  if c.k == ast.K_LOGICAL and c.op == "or" {
    let l = __cond_narrow(st, ctx, c.l);
    let r = __cond_narrow(st, ctx, c.r);
    if l.ok == 1 and r.ok == 1 and l.name == r.name {
      let out<vec<int>> = vec.new();
      var i = 0;
      while i < array.len(l.then_t) {
        vec.push(out, array.at(l.then_t, i));
        i = i + 1
      };
      i = 0;
      while i < array.len(r.then_t) {
        let x = array.at(r.then_t, i);
        var found = 0;
        var j = 0;
        while j < array.len(l.then_t) {
          if array.at(l.then_t, j) == x { found = 1 };
          j = j + 1
        };
        if found == 0 { vec.push(out, x) };
        i = i + 1
      };
      var else_ok = 0;
      var else_t<arr<int>> = [];
      if l.else_ok == 1 and r.else_ok == 1 {
        else_ok = 1;
        let eout<vec<int>> = vec.new();
        i = 0;
        while i < array.len(l.else_t) {
          let x = array.at(l.else_t, i);
          var j = 0;
          while j < array.len(r.else_t) {
            if array.at(r.else_t, j) == x {
              vec.push(eout, x);
              j = array.len(r.else_t)
            } else { j = j + 1 }
          };
          i = i + 1
        };
        else_t = vec.to_array(eout)
      };
      return record[ok:1, name:l.name, then_t:vec.to_array(out),
                    else_ok:else_ok, else_t:else_t]
    };
    return record[ok:0, name:"", then_t:[], else_ok:0, else_t:[]]
  };
  if c.k == ast.K_COMPARE and (c.op == "==" or c.op == "!=") {
    var var_name = "";
    var tag = -1;
    let cl = c.l;
    let cr = c.r;
    if cl.k == ast.K_FIELD {
      let cfr = cl.recv;
      if cfr.k == ast.K_SYM and cl.name == "k" {
        var_name = cfr.name;
        tag = __const_int(st, ctx, cr)
      }
    };
    if var_name == "" {
      if cr.k == ast.K_FIELD {
        let cfr = cr.recv;
        if cfr.k == ast.K_SYM and cr.name == "k" {
          var_name = cfr.name;
          tag = __const_int(st, ctx, cl)
        }
      }
    };
    if tag < 0 {
      return record[ok:0, name:"", then_t:[], else_ok:0, else_t:[]]
    };
    let tid = __lookup(ctx, var_name);
    if tid < 0 {
      return record[ok:0, name:"", then_t:[], else_ok:0, else_t:[]]
    };
    let tr = __resolve(st, tid);
    let tn = vec.get(st.nodes, tr);
    if tn.kind != K_ENUM {
      return record[ok:0, name:"", then_t:[], else_ok:0, else_t:[]]
    };
    let match_t<vec<int>> = vec.new();
    let other_t<vec<int>> = vec.new();
    let xs = tn.xs;
    var i = 0;
    while i < array.len(xs) {
      let rid = __resolve(st, array.at(xs, i));
      let rn = vec.get(st.nodes, rid);
      if rn.a == tag { vec.push(match_t, rid) } else { vec.push(other_t, rid) };
      i = i + 1
    };
    if c.op == "==" {
      return record[ok:1, name:var_name, then_t:vec.to_array(match_t),
                    else_ok:1, else_t:vec.to_array(other_t)]
    };
    return record[ok:1, name:var_name, then_t:vec.to_array(other_t),
                  else_ok:1, else_t:vec.to_array(match_t)]
  };
  record[ok:0, name:"", then_t:[], else_ok:0, else_t:[]]
};

let __is_ref_kind = lmb (let kind<int>)<int> {
  if kind == K_STR or kind == K_ARR or kind == K_REC
     or kind == K_FN or kind == K_HANDLE or kind == K_ENUM { return 1 };
  0
};

let __kbit = lmb (let kind<int>)<int> {
  if kind == K_NULLABLE { return B_NULL };
  if kind == K_INT { return B_INT };
  if kind == K_FLOAT { return B_FLOAT };
  if kind == K_STR { return B_STR };
  if kind == K_NULL { return B_NULL };
  if kind == K_HANDLE { return B_HANDLE };
  if kind == K_ARR { return B_ARR };
  if kind == K_REC { return B_REC };
  if kind == K_FN { return B_FN };
  if kind == K_OPTION { return B_OPTION };
  B_FN
};

let __mask_ok = lmb (let mask<int>, let kind<int>)<int> {
  if mask == 0 { return 1 };
  if kind == K_UNKNOWN or kind == K_VAR { return 1 };
  if mask & __kbit(kind) != 0 { 1 } else { 0 }
};

let __err = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<Node?>,  let line<int>,  let col<int>,  let msg<str>)<null> {
  if vec.len(st.errors) < 500 {
    vec.push(st.errors,
             string.format("{}:{}:{}: {}",
                           [st.mod_name, line, col, msg]))
  }
};

let __err_node = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let msg<str>)<null> {
  __err(st, null, node.line, node.col, msg)
};

let __hard = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let msg<str>)<null> {
  if vec.len(st.hard) < 100 {
    let hline = string.format("{}:{}:{}: {}",
                              [st.mod_name, node.line, node.col, msg]);
    if map.has(__hard_seen, hline) == 0 {
      map.put(__hard_seen, hline, 1);
      vec.push(st.hard, hline)
    }
  }
};

let __hard_plain = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let msg<str>)<null> {
  if vec.len(st.hard) < 100 {
    let hline = string.format("{}:1:1: {}", [st.mod_name, msg]);
    if map.has(__hard_seen, hline) == 0 {
      map.put(__hard_seen, hline, 1);
      vec.push(st.hard, hline)
    }
  }
};

let __defer_check = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let tid<int>,  let what<str>,  let allowed<arr<int>>)<null> {
  vec.push(st.checks, record[ mod: st.mod_name, line: node.line,
                              col: node.col, tid: tid, what: what,
                              allowed: allowed ])
};

let __bump_mismatch = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<null> {
  st.stats.mismatches = st.stats.mismatches + 1;
  if st.strict > 0 {
    st.mod_mismatches = st.mod_mismatches + 1
  }
};

;; 给一个类型（可能是未绑定变量）加"允许 kind"约束。
let __constrain = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let id<int>,  let mask<int>,  let node<T>,  let what<str>)<null> {
  let r = __resolve(st, id);
  let n = vec.get(st.nodes, r);
  if n.kind == K_VAR {
    if n.b == 0 {
      n.b = mask
    } else {
      let narrowed = n.b & mask;
      if n.strict != 0 and narrowed != n.b {
        __hard(st, node, string.format("type mismatch: {} requires {} but generic bound allows {}",
                                       [what, __mask_name(mask), __mask_name(n.b)]))
      };
      n.b = narrowed;
      if n.b == 0 {
        __bump_mismatch(st);
        n.b = 0
      }
    }
  } else {
    if __mask_ok(mask, n.kind) == 0 {
      __bump_mismatch(st)
    }
  };
  null
};

let __check_mask = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let tid<int>,  let mask<int>,  let what<str>)<null> {
  let k = __kind(st, tid);
  if k != K_UNKNOWN and k != K_VAR and __mask_ok(mask, k) == 0 {
    __hard(st, node, string.format("type mismatch: {} ({})", [what, __tk_name(k)]))
  };
  __constrain(st, tid, mask, node, what)
};

let __need_mask = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let tid<int>,  let mask<int>,  let what<str>)<null> {
  let k = __kind(st, tid);
  if st.strict > 0 and k != K_UNKNOWN and k != K_VAR
     and __mask_ok(mask, k) == 0 {
    __hard(st, node, string.format("type mismatch: {} ({})", [what, __tk_name(k)]))
  };
  __constrain(st, tid, mask, node, what)
};

let __mask_name = lmb (let mask<int>)<str> {
  if mask == B_NUM { return "int or float" };
  if mask == B_STR { return "str" };
  if mask == B_INT { return "int" };
  if mask == B_REC { return "rec" };
  if mask == B_ARR { return "arr" };
  if mask == B_FN { return "function" };
  if mask == B_OPTION { return "Option" };
  if mask == (B_INT | B_STR) { return "int or str" };
  if mask == (B_STR | B_ARR) { return "str or arr" };
  if mask == (B_STR | B_ARR | B_REC) { return "str, arr or rec" };
  if mask == (B_ARR | B_STR) { return "str or arr" };
  "value"
};

;; ── 统一 ──────────────────────────────────────────────────────────────
;; 成功返回统一后的类型 id；失配记一条错误并返回 unknown（避免级联误报）。
;; 递归类型（var 绑定到含自己的类型）在 occurs check 处打断，避免构造环。

let __occurs = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let needle<int>, let t<int>, let depth<int>)<int> {
  if depth > 40 { return 0 };
  let r = __resolve(st, t);
  if r == needle { return 1 };
  let n = vec.get(st.nodes, r);
  if n.kind == K_ARR { return __occurs(st, needle, n.a, depth + 1) };
  if n.kind == K_OPTION { return __occurs(st, needle, n.a, depth + 1) };
  if n.kind == K_FN {
    var i = 0;
    while i < array.len(n.xs) {
      if __occurs(st, needle, array.at(n.xs, i), depth + 1) == 1 { return 1 };
      i = i + 1
    };
    return __occurs(st, needle, n.a, depth + 1)
  };
  if n.kind == K_REC {
    var i = 0;
    while i < array.len(n.xs) {
      if __occurs(st, needle, array.at(n.xs, i), depth + 1) == 1 { return 1 };
      i = i + 1
    };
    return 0
  };
  0
};

let __unify = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let a<int>,  let b<int>,  let what<str>)<int> {
  __unify_d(st, node, a, b, what, 0)
};

let __poison = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let id<int>)<null> {
  let n = vec.get(st.nodes, id);
  if n.kind == K_VAR { n.a = T_UNKNOWN }
};

let __unify_d = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let a<int>,  let b<int>,  let what<str>,  let depth<int>)<int> {
  if depth > 40 { return T_UNKNOWN };
  let oa = a;
  let ob = b;
  let ra = __resolve(st, a);
  let rb = __resolve(st, b);
  if ra == rb { return ra };
  let na = vec.get(st.nodes, ra);
  let nb = vec.get(st.nodes, rb);
  let ka = na.kind;
  let kb = nb.kind;

  ;; unknown 是"没有信息"：与谁统一都不改变对方。
  if ka == K_UNKNOWN { return rb };
  if kb == K_UNKNOWN { return ra };

  if ka == K_VAR {
    if na.poly == 1 {
      if kb == K_VAR and nb.poly == 0 { nb.a = ra };
      return ra
    };
    if kb == K_VAR {
      if nb.poly == 1 { na.a = rb; return rb };
      var m = na.b;
      if m == 0 { m = nb.b; } else { if nb.b != 0 { m = m & nb.b } };
      if m == 0 {
        na.a = rb;
        return rb
      };
      nb.b = m;
      na.a = rb;
      return rb
    };
    if __mask_ok(na.b, kb) == 0 {
      __bump_mismatch(st);
      return T_UNKNOWN
    };
    if __occurs(st, ra, rb, 0) == 1 {
      __bump_mismatch(st);
      return T_UNKNOWN
    };
    na.a = rb;
    return rb
  };

  if kb == K_VAR {
    if nb.poly == 1 { return rb };
    if __mask_ok(nb.b, ka) == 0 {
      __bump_mismatch(st);
      return T_UNKNOWN
    };
    if __occurs(st, rb, ra, 0) == 1 {
      __bump_mismatch(st);
      return T_UNKNOWN
    };
    nb.a = ra;
    return ra
  };

  if ka == K_ENUM and kb == K_ENUM {
    var uia = 0;
    while uia < array.len(na.xs) {
      let ria = __resolve(st, array.at(na.xs, uia));
      let rna = vec.get(st.nodes, ria);
      var uib = 0;
      while uib < array.len(nb.xs) {
        let rib = __resolve(st, array.at(nb.xs, uib));
        let rnb = vec.get(st.nodes, rib);
        if rna.kind == K_REC and rnb.kind == K_REC and rna.a == rnb.a {
          __unify_d(st, node, ria, rib, what, depth + 1)
        };
        uib = uib + 1
      };
      uia = uia + 1
    };
    return __enum_union(st, na, nb)
  };
  if ka == K_ENUM and kb == K_REC {
    if __enum_match_rec(st, na, rb, depth) >= 0 { return ra };
    var all_ok = 1;
    let xs0 = na.xs;
    var ii = 0;
    while ii < array.len(xs0) {
      let rid = __resolve(st, array.at(xs0, ii));
      if __compat(st, rid, rb, 0) == 0 { all_ok = 0 };
      ii = ii + 1
    };
    if all_ok == 1 { return ra };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if ka == K_REC and kb == K_ENUM {
    if __enum_match_rec(st, nb, ra, depth) >= 0 { return rb };
    var all_ok = 1;
    let xs1 = nb.xs;
    var ii = 0;
    while ii < array.len(xs1) {
      let rid = __resolve(st, array.at(xs1, ii));
      if __compat(st, ra, rid, 0) == 0 { all_ok = 0 };
      ii = ii + 1
    };
    if all_ok == 1 { return rb };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if ka == K_OPTION and kb == K_REC {
    let ok = __option_rec(st, nb);
    if ok == 1 { return ra };
    if ok == 2 {
      let e = __unify_d(st, node, na.a, array.at(nb.xs, 1), what, depth + 1);
      return __option(st, e)
    };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if ka == K_REC and kb == K_OPTION {
    let ok = __option_rec(st, na);
    if ok == 1 { return rb };
    if ok == 2 {
      let e = __unify_d(st, node, nb.a, array.at(na.xs, 1), what, depth + 1);
      return __option(st, e)
    };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if ka != kb {
    if ka == K_NULLABLE and kb == K_NULL { return ra };
    if kb == K_NULLABLE and ka == K_NULL { return rb };
    if ka == K_NULLABLE and __is_ref_kind(kb) == 1 {
      let inner = __unify_d(st, node, na.a, rb, what, depth + 1);
      return __nullable(st, inner)
    };
    if kb == K_NULLABLE and __is_ref_kind(ka) == 1 {
      let inner = __unify_d(st, node, nb.a, ra, what, depth + 1);
      return __nullable(st, inner)
    };
    __bump_mismatch(st);
    if ka == K_REC or kb == K_REC {
      __poison(st, oa);
      __poison(st, ob)
    };
    return T_UNKNOWN
  };

  if ka == K_ARR {
    if __kind(st, na.a) == K_NULL { return __arr(st, nb.a) };
    if __kind(st, nb.a) == K_NULL { return __arr(st, na.a) };
    let e = __unify_d(st, node, na.a, nb.a, "array element", depth + 1);
    return __arr(st, e)
  };

  if ka == K_OPTION {
    let e = __unify_d(st, node, na.a, nb.a, "Option element", depth + 1);
    return __option(st, e)
  };

  if ka == K_NULLABLE {
    let e = __unify_d(st, node, na.a, nb.a, "nullable", depth + 1);
    return __nullable(st, e)
  };

  if ka == K_FN {
    let rest_a = na.b;
    let rest_b = nb.b;
    if rest_a != 0 or rest_b != 0 { return T_UNKNOWN };
    let pa = na.xs;
    let pb = nb.xs;
    if array.len(pa) != array.len(pb) {
      __bump_mismatch(st);
      return T_UNKNOWN
    };
    let out<vec<int>> = vec.new();
    var i = 0;
    while i < array.len(pa) {
      let p = __unify_d(st, node, array.at(pa, i), array.at(pb, i),
                      string.format("{} param {}", [what, i]), depth + 1);
      vec.push(out, p);
      i = i + 1
    };
    let rt = __unify_d(st, node, na.a, nb.a, string.format("{} return", [what]), depth + 1);
    __fn(st, vec.to_array(out), rt, 0)
  } else if ka == K_REC {
    let names_a = na.ys;
    let names_b = nb.ys;
    let types_a = na.xs;
    let types_b = nb.xs;
    if array.len(names_b) < array.len(names_a) {
      __bump_mismatch(st);
      __poison(st, oa);
      __poison(st, ob);
      return T_UNKNOWN
    };
    let out<vec<int>> = vec.new();
    var i = 0;
    while i < array.len(names_a) {
      if array.at(names_a, i) != array.at(names_b, i) {
        __bump_mismatch(st);
        __poison(st, oa);
        __poison(st, ob);
        return T_UNKNOWN
      };
      vec.push(out, __unify_d(st, node, array.at(types_a, i), array.at(types_b, i),
                            string.format("{}.{}", [what, array.at(names_a, i)]), depth + 1));
      i = i + 1
    };
    __rec(st, names_a, vec.to_array(out))
  } else {
    ra
  }
};

;; 分支合并：相同/可合并才合并，否则 unknown（T2a 不建并集）。
let __unify_join_vars = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let a<int>, let b<int>, let depth<int>)<null> {
  if depth > 16 { return null };
  let ra = __resolve(st, a);
  let rb = __resolve(st, b);
  if ra == rb { return null };
  let na = vec.get(st.nodes, ra);
  let nb = vec.get(st.nodes, rb);
  if na.kind == K_UNKNOWN or nb.kind == K_UNKNOWN { return null };
  if na.kind == K_VAR and na.poly == 0 {
    if nb.kind == K_VAR {
      if nb.poly == 0 {
        var m = na.b;
        if m == 0 { m = nb.b } else if nb.b != 0 { m = m & nb.b };
        if m != 0 { nb.b = m };
        na.a = rb
      }
    } else if __mask_ok(na.b, nb.kind) == 1 {
      na.a = rb
    };
    return null
  };
  if nb.kind == K_VAR and nb.poly == 0 {
    if __mask_ok(nb.b, na.kind) == 1 {
      nb.a = ra
    };
    return null
  };
  if na.kind == K_REC and nb.kind == K_REC {
    if array.len(na.xs) == array.len(nb.xs) and array.len(na.ys) == array.len(nb.ys) {
      var fi = 0;
      var same = 1;
      while fi < array.len(na.ys) {
        if array.at(na.ys, fi) != array.at(nb.ys, fi) { same = 0 };
        fi = fi + 1
      };
      if same == 1 {
        fi = 0;
        while fi < array.len(na.xs) {
          __unify_join_vars(st, array.at(na.xs, fi), array.at(nb.xs, fi), depth + 1);
          fi = fi + 1
        }
      }
    };
    return null
  };
  if na.kind == K_ARR and nb.kind == K_ARR {
    __unify_join_vars(st, na.a, nb.a, depth + 1);
    return null
  };
  if (na.kind == K_OPTION and nb.kind == K_OPTION)
     or (na.kind == K_NULLABLE and nb.kind == K_NULLABLE) {
    __unify_join_vars(st, na.a, nb.a, depth + 1);
    return null
  };
  if na.kind == K_ENUM and nb.kind == K_ENUM {
    var ei = 0;
    while ei < array.len(na.xs) {
      let va = __resolve(st, array.at(na.xs, ei));
      let van = vec.get(st.nodes, va);
      var ej = 0;
      while ej < array.len(nb.xs) {
        let vb = __resolve(st, array.at(nb.xs, ej));
        let vbn = vec.get(st.nodes, vb);
        if van.kind == K_REC and vbn.kind == K_REC and van.a == vbn.a
           and array.at(na.ys, ei) == array.at(nb.ys, ej) {
          __unify_join_vars(st, va, vb, depth + 1)
        };
        ej = ej + 1
      };
      ei = ei + 1
    }
  };
  null
};

let __join = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let a<int>, let b<int>)<int> {
  if __kind(st, a) == K_NEWTYPE or __kind(st, b) == K_NEWTYPE {
    if __kind(st, a) == K_NEWTYPE and __kind(st, b) == K_NEWTYPE and __resolve(st, a) == __resolve(st, b) { return __resolve(st, a) };
    return T_UNKNOWN
  };
  let ra = __resolve(st, a);
  let rb = __resolve(st, b);
  if ra == rb { return ra };
  let na = vec.get(st.nodes, ra);
  let nb = vec.get(st.nodes, rb);
  if na.kind == K_UNKNOWN or nb.kind == K_UNKNOWN { return T_UNKNOWN };
  if na.kind == K_VAR { return ra };
  if nb.kind == K_VAR { return rb };
  if na.kind == K_ENUM and nb.kind == K_ENUM {
    __unify_join_vars(st, ra, rb, 0);
    return __enum_union(st, na, nb)
  };
  if na.kind == K_ENUM and nb.kind == K_REC {
    if __enum_match_rec(st, na, rb, 0) >= 0 { return ra };
    return T_UNKNOWN
  };
  if na.kind == K_REC and nb.kind == K_ENUM {
    if __enum_match_rec(st, nb, ra, 0) >= 0 { return rb };
    return T_UNKNOWN
  };
  if na.kind == K_OPTION and nb.kind == K_REC and __option_rec(st, nb) > 0 { return ra };
  if nb.kind == K_OPTION and na.kind == K_REC and __option_rec(st, na) > 0 { return rb };
  if na.kind == K_REC and nb.kind == K_REC {
    let oa = __option_rec(st, na);
    let ob = __option_rec(st, nb);
    if oa > 0 and ob > 0 {
      if oa == 2 and ob == 2 {
        return __option(st, __join(st, array.at(na.xs, 1), array.at(nb.xs, 1)))
      };
      if oa == 2 { return __option(st, array.at(na.xs, 1)) };
      if ob == 2 { return __option(st, array.at(nb.xs, 1)) };
      return ra
    }
  };
  if na.kind != nb.kind { return T_UNKNOWN };
  if na.kind == K_ARR {
    let e = __join(st, na.a, nb.a);
    return __arr(st, e)
  };
  if na.kind == K_OPTION {
    let e = __join(st, na.a, nb.a);
    return __option(st, e)
  };
  if na.kind == K_REC {
    let names = na.ys;
    if array.len(names) != array.len(nb.ys) { return T_UNKNOWN };
    var i = 0;
    let out<vec<int>> = vec.new();
    while i < array.len(names) {
      if array.at(names, i) != array.at(nb.ys, i) { return T_UNKNOWN };
      vec.push(out, __join(st, array.at(na.xs, i), array.at(nb.xs, i)));
      i = i + 1
    };
    return __rec(st, names, vec.to_array(out))
  };
  T_UNKNOWN
};

;; ── 延迟规则（重载运算符/索引的结果类型）──────────────────────────────

let __rule = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let kind<str>, let op<str>, let a<int>, let b<int>, let out<int>)<int> {
  vec.push(st.rules, record[ kind: kind, op: op, a: a, b: b, out: out ]);
  out
};

;; 把一个结果变量设为具体类型（已有值则不动）。
let __set_out = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let out<int>, let t<int>)<null> {
  let r = __resolve(st, out);
  let n = vec.get(st.nodes, r);
  if n.kind == K_VAR and n.a < 0 {
    n.a = __resolve(st, t)
  };
  null
};

let __solve_rules = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<null> {
  var pass = 0;
  while pass < 3 {
    var i = 0;
    while i < vec.len(st.rules) {
      let rule = vec.get(st.rules, i);
      let ka = __kind(st, rule.a);
      if rule.kind == "arith" {
        let kb = __kind(st, rule.b);
        if ka == K_FLOAT or kb == K_FLOAT {
          __set_out(st, rule.out, T_FLOAT)
        } else if ka == K_INT and kb == K_INT {
          __set_out(st, rule.out, T_INT)
        }
      } else if rule.kind == "at" {
        if ka == K_STR {
          __set_out(st, rule.out, T_INT)
        } else if ka == K_ARR {
          let n = __node(st, rule.a);
          __set_out(st, rule.out, n.a)
        }
      } else if rule.kind == "slice" {
        if ka == K_STR {
          __set_out(st, rule.out, T_STR)
        } else if ka == K_ARR {
          let n = __node(st, rule.a);
          __set_out(st, rule.out, __arr(st, n.a))
        }
      };
      i = i + 1
    };
    pass = pass + 1
  };
  null
};

;; ── 作用域 ────────────────────────────────────────────────────────────

let __ctx = lmb (let mod_name<str>, let ret<int>)<record[scopes:vec<map<str,int>>, ret:int]> {
  record[ scopes: vec.new(), ret: ret ]
};

let __push_scope = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>)<null> {
  vec.push(ctx.scopes, map.new())
};

let __pop_scope = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>)<null> {
  vec.pop(ctx.scopes);
  null
};

let __scope_top = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>)<map<str,int>> {
  vec.get(ctx.scopes, vec.len(ctx.scopes) - 1)
};

let __declare = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>, let name<str>, let tid<int>)<null> {
  map.put(__scope_top(ctx), name, tid);
  null
};

let __lookup = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>, let name<str>)<int> {
  var i = vec.len(ctx.scopes) - 1;
  while i >= 0 {
    let frame = vec.get(ctx.scopes, i);
    if map.has(frame, name) == 1 {
      return map.get(frame, name)
    };
    i = i - 1
  };
  -1
};

let __set_var_type = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>, let name<str>, let tid<int>)<int> {
  let frame = __scope_top(ctx);
  var old = -1;
  if map.has(frame, name) == 1 { old = map.get(frame, name) };
  map.put(frame, name, tid);
  old
};

let __restore_var_type = lmb (let ctx<record[scopes:vec<map<str,int>>, ret:int]>, let name<str>, let old<int>)<null> {
  let frame = __scope_top(ctx);
  if old >= 0 { map.put(frame, name, old) } else { map.remove(frame, name) };
  null
};

;; ── 角色与 c_bind ─────────────────────────────────────────────────────

let __role_type = lmb (let role<str>)<int> {
  if role == "int" { return T_INT };
  if role == "float" { return T_FLOAT };
  if role == "str" or role == "cstr" { return T_STR };
  if role == "handle" or role == "handle!" { return T_HANDLE };
  if role == "none" { return T_NULL };
  if role == "status" { return T_INT };
  if role == "bytes" { return T_STR };
  if role == "int_ptr" { return T_INT };
  if role == "float_ptr" { return T_FLOAT };
  if role == "out_bytes" or role == "out_buf" { return T_INT };
  T_UNKNOWN
};

;; c_bind_func 的类型：先查特殊原语表（02 §3 的"参数类型 → 返回"），
;; 其余用角色表；value 角色是 unknown。
let __bind_func_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<record[k:int, line:int, col:int, symbol:str, params:arr<str>, ret:str]>)<int> {
  let sym = node.symbol;
  if sym == "nb_len" {
    let p = __new_node(st, K_VAR, -1, B_STR | B_ARR | B_REC, [], []);
    let nd_p = vec.get(st.nodes, p);
    nd_p.poly = 1;
    return __fn(st, [p], T_INT, 0)
  };
  if sym == "nb_at" {
    let p = __new_node(st, K_VAR, -1, B_STR | B_ARR, [], []);
    let nd_p = vec.get(st.nodes, p);
    nd_p.poly = 1;
    let out = __poly_var(st);
    __rule(st, "at", sym, p, -1, out);
    return __fn(st, [p, T_INT], out, 0)
  };
  if sym == "nb_set_at" {
    let elem = __poly_var(st);
    let r = __new_node(st, K_VAR, -1, B_ARR, [], []);
    let nd_r = vec.get(st.nodes, r);
    nd_r.poly = 1;
    let a = __arr(st, elem);
    __unify(st, node, r, a, "set_at");
    return __fn(st, [a, T_INT, elem], T_NULL, 0)
  };
  if sym == "nb_filled" {
    let elem = __poly_var(st);
    return __fn(st, [T_INT, elem], __arr(st, elem), 0)
  };
  if sym == "nb_arr_grow" {
    let elem = __poly_var(st);
    let a = __arr(st, elem);
    return __fn(st, [a, T_INT], a, 0)
  };
  if sym == "nb_slice" {
    let v = __new_node(st, K_VAR, -1, B_STR | B_ARR, [], []);
    let nd_v = vec.get(st.nodes, v);
    nd_v.poly = 1;
    let out = __poly_var(st);
    __rule(st, "slice", sym, v, -1, out);
    return __fn(st, [v, T_INT, T_INT], out, 0)
  };
  if sym == "nb_keys" {
    let r = __new_node(st, K_VAR, -1, B_REC, [], []);
    let nd_r = vec.get(st.nodes, r);
    nd_r.poly = 1;
    return __fn(st, [r], __arr(st, T_STR), 0)
  };
  if sym == "nb_has_field" {
    let r = __new_node(st, K_VAR, -1, B_REC, [], []);
    let nd_r = vec.get(st.nodes, r);
    nd_r.poly = 1;
    return __fn(st, [r, T_STR], T_INT, 0)
  };
  if sym == "nb_from_bytes" {
    return __fn(st, [__arr(st, T_INT), T_INT, T_INT], T_STR, 0)
  };
  if sym == "nb_join" {
    return __fn(st, [__arr(st, T_STR), T_STR], T_STR, 0)
  };
  if sym == "nb_join_n" {
    return __fn(st, [__arr(st, T_STR), T_INT, T_STR], T_STR, 0)
  };
  if sym == "nb_to_string_float" {
    return __fn(st, [T_FLOAT], T_STR, 0)
  };
  if sym == "nb_int_to_string" {
    return __fn(st, [T_INT], T_STR, 0)
  };
  if sym == "nb_value_to_string" {
    return __fn(st, [T_UNKNOWN], T_STR, 0)
  };
  if sym == "nb_format_values" {
    return __fn(st, [T_STR, T_UNKNOWN], T_STR, 0)
  };
  if sym == "nb_parse_float" {
    return __fn(st, [T_STR], T_FLOAT, 0)
  };
  if sym == "nb_character" {
    return __fn(st, [T_INT], T_STR, 0)
  };
  if sym == "nb_panic" {
    return __fn(st, [T_UNKNOWN], T_NULL, 0)
  };
  if sym == "nb_type_of" {
    return __fn(st, [T_UNKNOWN], T_STR, 0)
  };
  if sym == "nb_arguments" {
    return __fn(st, [], __arr(st, T_STR), 0)
  };
  if sym == "nb_executable_path" {
    return __fn(st, [], T_STR, 0)
  };
  if sym == "nb_at_opt" {
    let p = __new_node(st, K_VAR, -1, B_STR | B_ARR, [], []);
    let nd_p = vec.get(st.nodes, p);
    nd_p.poly = 1;
    let out = __poly_var(st);
    __rule(st, "at", sym, p, -1, out);
    return __fn(st, [p, T_INT], __option(st, out), 0)
  };
  if sym == "nb_is_str" {
    return __fn(st, [T_UNKNOWN], T_INT, 0)
  };
  if sym == "nb_read_fd" {
    return __fn(st, [T_INT, T_INT], T_STR, 0)
  };
  if sym == "nb_write_fd" {
    return __fn(st, [T_INT, T_STR], T_NULL, 0)
  };
  if sym == "nb_open" {
    return __fn(st, [T_STR, T_INT, T_INT], T_INT, 0)
  };
  if sym == "nb_close" {
    return __fn(st, [T_INT], T_NULL, 0)
  };
  if sym == "nb_isatty" {
    return __fn(st, [T_INT], T_INT, 0)
  };
  if sym == "nb_environment" {
    return __fn(st, [T_STR], __nullable(st, T_STR), 0)
  };
  if sym == "nb_exit" {
    return __fn(st, [T_INT], T_NULL, 0)
  };
  if sym == "nb_file_exists" {
    return __fn(st, [T_STR], T_INT, 0)
  };
  if sym == "nb_to_float" {
    return __fn(st, [T_UNKNOWN], T_FLOAT, 0)
  };
  if sym == "nb_to_int" {
    return __fn(st, [T_UNKNOWN], T_INT, 0)
  };
  if sym == "nb_format_ok" {
    return __fn(st, [T_STR, T_INT], T_INT, 0)
  };
  if sym == "nb_format_fast" {
    return __fn(st, [T_STR, __arr(st, T_STR), T_INT], T_STR, 0)
  };
  if sym == "nb_vec_to_arr" {
    let elem = __poly_var(st);
    let blocks = __arr(st, __arr(st, elem));
    return __fn(st, [blocks, T_INT], __arr(st, elem), 0)
  };
  if sym == "nb_vec_push" {
    return __fn(st, [T_UNKNOWN, T_UNKNOWN], T_NULL, 0)
  };
  if sym == "nb_array_get_or" {
    return __fn(st, [T_UNKNOWN, T_UNKNOWN, T_UNKNOWN], T_UNKNOWN, 0)
  };
  if sym == "nb_array_first_opt" or sym == "nb_array_last_opt" {
    return __fn(st, [T_UNKNOWN], T_UNKNOWN, 0)
  };
  if sym == "nb_array_is_empty" {
    return __fn(st, [T_UNKNOWN], T_INT, 0)
  };
  if sym == "nb_array_reverse" {
    return __fn(st, [T_UNKNOWN], T_NULL, 0)
  };
  if sym == "nb_array_swap" {
    return __fn(st, [T_UNKNOWN, T_UNKNOWN, T_UNKNOWN], T_NULL, 0)
  };
  if sym == "nb_array_fill" {
    return __fn(st, [T_UNKNOWN, T_UNKNOWN], T_NULL, 0)
  };
  if sym == "nb_array_index_of" or sym == "nb_array_last_index_of" or sym == "nb_array_contains" or sym == "nb_array_count" {
    return __fn(st, [T_UNKNOWN, T_UNKNOWN], T_INT, 0)
  };
  if sym == "nb_array_copy" {
    return __fn(st, [T_UNKNOWN], T_UNKNOWN, 0)
  };
  if sym == "nb_array_sort" {
    return __fn(st, [T_UNKNOWN], T_NULL, 0)
  };
  if sym == "nb_array_first" or sym == "nb_array_last" or sym == "nb_array_min" or sym == "nb_array_max" or sym == "nb_array_sum" or sym == "nb_array_product" {
    return __fn(st, [T_UNKNOWN], T_UNKNOWN, 0)
  };
  if sym == "nb_array_find_opt" or sym == "nb_array_find_last_opt" or sym == "nb_array_concat" {
    return __fn(st, [T_UNKNOWN, T_UNKNOWN], T_UNKNOWN, 0)
  };
  if sym == "nb_array_sorted" or sym == "nb_array_reversed" or sym == "nb_array_unique" {
    return __fn(st, [T_UNKNOWN], T_UNKNOWN, 0)
  };
  if sym == "nb_file_remove" {
    return __fn(st, [T_STR], T_INT, 0)
  };
  if sym == "nb_file_size" {
    return __fn(st, [T_STR], T_INT, 0)
  };
  if sym == "nb_file_rename" {
    return __fn(st, [T_STR, T_STR], T_INT, 0)
  };
  if sym == "nb_is_int" or sym == "nb_is_float" or sym == "nb_is_str" or sym == "nb_is_arr" or sym == "nb_is_rec" or sym == "nb_is_null" or sym == "nb_is_function" or sym == "nb_is_num" or sym == "nb_is_handle" {
    return __fn(st, [T_UNKNOWN], T_INT, 0)
  };
  if sym == "nb_parse_int_opt" {
    return __fn(st, [T_STR], __option(st, T_INT), 0)
  };
  if sym == "nb_parse_float_opt" {
    return __fn(st, [T_STR], __option(st, T_FLOAT), 0)
  };
  if sym == "nb_field" {
    return __fn(st, [T_UNKNOWN, T_STR], T_UNKNOWN, 0)
  };
  if sym == "nb_set_field" {
    return __fn(st, [T_UNKNOWN, T_STR, T_UNKNOWN], T_NULL, 0)
  };
  ;; 通用：按角色表；rest 记 rest 标志（任意元数）。
  let params<vec<int>> = vec.new();
  var rest = 0;
  var i = 0;
  while i < array.len(node.params) {
    let role = array.at(node.params, i);
    if role == "rest" {
      rest = 1
    } else {
      vec.push(params, __role_type(role))
    };
    i = i + 1
  };
  __fn(st, vec.to_array(params), __role_type(node.ret), rest)
};

let __bind_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<Node>)<int> {
  if node.k == ast.K_BIND_FUNC { return __bind_func_type(st, node) };
  if node.k == ast.K_BIND_VALUE { return __role_type(node.ret) };
  if node.k == ast.K_BIND_FIELD {
    return __fn(st, [T_HANDLE], __role_type(node.role), 0)
  };
  if node.k == ast.K_BIND_FIELD_SET {
    return __fn(st, [T_HANDLE, __role_type(node.role)], T_NULL, 0)
  };
  if node.k == ast.K_BIND_DEREF {
    return __fn(st, [T_HANDLE], __role_type(node.role), 0)
  };
  if node.k == ast.K_BIND_DEREF_SET {
    return __fn(st, [T_HANDLE, __role_type(node.role)], T_NULL, 0)
  };
  __fn(st, [], T_HANDLE, 0)
};

;; ── v4 类型标注解析 ───────────────────────────────────────────────────

let __int_sub_code = lmb (let name<str>)<int> {
  if name == "int" or name == "i64" { return 0 };
  if name == "i8" { return 1 };
  if name == "i16" { return 2 };
  if name == "i32" { return 3 };
  if name == "isize" { return 4 };
  if name == "u8" { return 5 };
  if name == "u16" { return 6 };
  if name == "u32" { return 7 };
  if name == "u64" or name == "uint" { return 8 };
  if name == "usize" { return 9 };
  if name == "bool" { return 10 };
  if name == "char" { return 11 };
  -1
};

let __float_sub_code = lmb (let name<str>)<int> {
  if name == "float" or name == "f64" { return 0 };
  if name == "f32" { return 1 };
  -1
};

let __prim_name_i = lmb (let sub<int>)<str> {
  if sub == 1 { return "i8" };
  if sub == 2 { return "i16" };
  if sub == 3 { return "i32" };
  if sub == 4 { return "isize" };
  if sub == 5 { return "u8" };
  if sub == 6 { return "u16" };
  if sub == 7 { return "u32" };
  if sub == 8 { return "u64" };
  if sub == 9 { return "usize" };
  if sub == 10 { return "bool" };
  if sub == 11 { return "char" };
  "int"
};

let __prim_name_f = lmb (let sub<int>)<str> {
  if sub == 1 { return "f32" };
  "float"
};

let __ann_type_base = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ty<NodeType>)<int> {
  let isub = __int_sub_code(ty.name);
  if isub == 0 { return T_INT };
  if isub > 0 { return __new_node(st, K_INT, isub, 0, [], []) };
  let fsub = __float_sub_code(ty.name);
  if fsub == 0 { return T_FLOAT };
  if fsub > 0 { return __new_node(st, K_FLOAT, fsub, 0, [], []) };
  if ty.name == "str" { return T_STR };
  if ty.name == "null" { return T_NULL };
  if ty.name == "handle" { return T_HANDLE };
  if ty.name == "arr" {
    return __arr(st, __ann_type(st, array.at(ty.args, 0)))
  };
  if ty.name == "record" {
    let names<vec<str>> = vec.new();
    let types<vec<int>> = vec.new();
    var i = 0;
    while i < array.len(ty.fields) {
      let f = array.at(ty.fields, i);
      vec.push(names, f.name);
      vec.push(types, __ann_type(st, f.type));
      i = i + 1
    };
    return __rec(st, vec.to_array(names), vec.to_array(types))
  };
  if ty.name == "fn" {
    let ps<vec<int>> = vec.new();
    var i = 0;
    while i + 1 < array.len(ty.args) {
      vec.push(ps, __ann_type(st, array.at(ty.args, i)));
      i = i + 1
    };
    let rt = __ann_type(st, array.at(ty.args, array.len(ty.args) - 1));
    return __fn(st, vec.to_array(ps), rt, 0)
  };
  if ty.name == "vec" {
    let et = __ann_type(st, array.at(ty.args, 0));
    let names = ["blocks", "size"];
    let types = [__arr(st, __arr(st, et)), T_INT];
    return __rec(st, names, types)
  };
  if ty.name == "wire" {
    let et = __ann_type(st, array.at(ty.args, 0));
    return __rec(st, ["buf", "head", "len"], [__arr(st, et), T_INT, T_INT])
  };
  if ty.name == "Option" {
    return __option(st, __ann_type(st, array.at(ty.args, 0)))
  };
  if ty.name == "map" {
    let kt = __ann_type(st, array.at(ty.args, 0));
    let vt = __ann_type(st, array.at(ty.args, 1));
    let names = ["keys", "vals", "slots", "size"];
    let types = [__arr(st, kt), __arr(st, vt), __arr(st, T_INT), T_INT];
    return __rec(st, names, types)
  };
  if map.has(__gnew_cache, ty.name) == 1 {
    let gd = map.get(__gnew_cache, ty.name);
    if array.len(ty.args) != array.len(gd.params) { return T_UNKNOWN };
    let gaa<vec<int>> = vec.new();
    var gai = 0;
    while gai < array.len(gd.params) {
      vec.push(gaa, __ann_type(st, array.at(ty.args, gai)));
      gai = gai + 1
    };
    if __check_type_bounds(st, gd.bounds, gaa) == 0 { return T_UNKNOWN };
    var gkey = ty.name;
    gai = 0;
    while gai < vec.len(gaa) {
      gkey = string.format("{}:{}", [gkey, vec.get(gaa, gai)]);
      gai = gai + 1
    };
    if map.has(__gnew_inst, gkey) == 1 { return map.get(__gnew_inst, gkey) };
    let gid = __new_node(st, K_NEWTYPE, 0, 0, [], []);
    map.put(__gnew_inst, gkey, gid);
    let gm<map<str,int>> = map.new();
    gai = 0;
    while gai < array.len(gd.params) {
      map.put(gm, array.at(gd.params, gai), vec.get(gaa, gai));
      gai = gai + 1
    };
    vec.push(__tparam_active, gm);
    let gut = __ann_type(st, gd.body);
    vec.pop(__tparam_active);
    let gun = vec.get(st.nodes, gid);
    gun.a = gut;
    return gid
  };
  if map.has(__newtype_cache, ty.name) == 1 {
    return map.get(__newtype_cache, ty.name)
  };
  if map.has(__genum_cache, ty.name) == 1 {
    let gd = map.get(__genum_cache, ty.name);
    if array.len(ty.args) != array.len(gd.params) { return T_UNKNOWN };
    let ga<vec<int>> = vec.new();
    var gai = 0;
    while gai < array.len(gd.params) {
      vec.push(ga, __ann_type(st, array.at(ty.args, gai)));
      gai = gai + 1
    };
    if __check_type_bounds(st, gd.bounds, ga) == 0 { return T_UNKNOWN };
    var gkey<str> = ty.name;
    gai = 0;
    while gai < vec.len(ga) {
      gkey = string.format("{}:{}", [gkey, vec.get(ga, gai)]);
      gai = gai + 1
    };
    if map.has(__genum_inst, gkey) == 1 {
      return map.get(__genum_inst, gkey)
    };
    let gm<map<str,int>> = map.new();
    gai = 0;
    while gai < array.len(gd.params) {
      map.put(gm, array.at(gd.params, gai), vec.get(ga, gai));
      gai = gai + 1
    };
    let geid = __new_node(st, K_ENUM, 0, 0, [], []);
    map.put(__genum_inst, gkey, geid);
    vec.push(__tparam_active, gm);
    let gvars = gd.variants;
    let gxs<vec<int>> = vec.new();
    let gys<vec<str>> = vec.new();
    var gi = 0;
    while gi < array.len(gvars) {
      let gv = array.at(gvars, gi);
      let gnames<vec<str>> = vec.new();
      let gtypes<vec<int>> = vec.new();
      vec.push(gnames, "k");
      vec.push(gtypes, T_INT);
      var fi = 0;
      while fi < array.len(gv.fields) {
        let ff = array.at(gv.fields, fi);
        vec.push(gnames, ff.name);
        vec.push(gtypes, __ann_type(st, ff.type));
        fi = fi + 1
      };
      let grid = __rec(st, vec.to_array(gnames), vec.to_array(gtypes));
      let grn = vec.get(st.nodes, grid);
      grn.a = gv.tag;
      vec.push(gxs, grid);
      vec.push(gys, gv.name);
      gi = gi + 1
    };
    vec.pop(__tparam_active);
    let gen = vec.get(st.nodes, geid);
    gen.xs = vec.to_array(gxs);
    gen.ys = vec.to_array(gys);
    return geid
  };
  if map.has(__galias_cache, ty.name) == 1 {
    let ad = map.get(__galias_cache, ty.name);
    if array.len(ty.args) != array.len(ad.params) {
      return T_UNKNOWN
    };
    let aa<vec<int>> = vec.new();
    var ai = 0;
    while ai < array.len(ad.params) {
      vec.push(aa, __ann_type(st, array.at(ty.args, ai)));
      ai = ai + 1
    };
    if __check_type_bounds(st, ad.bounds, aa) == 0 { return T_UNKNOWN };
    var akey = ty.name;
    ai = 0;
    while ai < vec.len(aa) {
      akey = string.format("{}:{}", [akey, vec.get(aa, ai)]);
      ai = ai + 1
    };
    if map.has(__galias_inst, akey) == 1 {
      return map.get(__galias_inst, akey)
    };
    let am<map<str,int>> = map.new();
    ai = 0;
    while ai < array.len(ad.params) {
      map.put(am, array.at(ad.params, ai), vec.get(aa, ai));
      ai = ai + 1
    };
    let abody = ad.body;
    if abody.name == "record" {
      if array.len(abody.args) > 0 {
        vec.push(__tparam_active, am);
        let ar0 = __ann_type(st, abody);
        vec.pop(__tparam_active);
        map.put(__galias_inst, akey, ar0);
        return ar0
      };
      let anames<vec<str>> = vec.new();
      var afi = 0;
      while afi < array.len(abody.fields) {
        vec.push(anames, array.at(abody.fields, afi).name);
        afi = afi + 1
      };
      let ahold = __new_node(st, K_REC, -1, 0,
                             array.filled(array.len(abody.fields), T_UNKNOWN),
                             vec.to_array(anames));
      map.put(__galias_inst, akey, ahold);
      vec.push(__tparam_active, am);
      let atypes<vec<int>> = vec.new();
      afi = 0;
      while afi < array.len(abody.fields) {
        vec.push(atypes, __ann_type(st, array.at(abody.fields, afi).type));
        afi = afi + 1
      };
      vec.pop(__tparam_active);
      let ahn = vec.get(st.nodes, ahold);
      ahn.xs = vec.to_array(atypes);
      return ahold
    };
    vec.push(__tparam_active, am);
    let ar = __ann_type(st, abody);
    vec.pop(__tparam_active);
    map.put(__galias_inst, akey, ar);
    return ar
  };
  if map.has(__alias_cache, ty.name) == 1 {
    return map.get(__alias_cache, ty.name)
  };
  if vec.len(__tparam_active) > 0 {
    let tpm = vec.get(__tparam_active, vec.len(__tparam_active) - 1);
    if map.has(tpm, ty.name) == 1 { return map.get(tpm, ty.name) }
  };
  let gkey = string.format("{}:{}", [st.mod_name, ty.name]);
  let gfound = map.get(__tvar_cache, gkey);
  if gfound != null { return gfound };
  let gid = __poly_var(st);
  map.put(__tvar_cache, gkey, gid);
  gid
};

let __check_known_type_arg = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let node<T>, let ty<NodeType>)<null> {
  let name = ty.name;
  var known = 0;
  if __int_sub_code(name) >= 0 or __float_sub_code(name) >= 0
     or name == "str" or name == "null"
     or name == "handle" or name == "arr" or name == "vec" or name == "wire" or name == "map"
     or name == "Option" or name == "Result" or name == "fn" or name == "record" {
    known = 1
  } else if map.has(__gnew_cache, name) == 1 or map.has(__newtype_cache, name) == 1
     or map.has(__genum_cache, name) == 1 or map.has(__galias_cache, name) == 1
     or map.has(__alias_cache, name) == 1 {
    known = 1
  } else if vec.len(__tparam_active) > 0 {
    let tpm = vec.get(__tparam_active, vec.len(__tparam_active) - 1);
    if map.has(tpm, name) == 1 { known = 1 }
  };
  if known == 0 and map.has(__tvar_cache, string.format("{}:{}", [st.mod_name, name])) == 1 {
    known = 1
  };
  if known == 0 {
    __hard(st, node, string.format("unknown type '{}' in explicit type argument", [name]))
  };
  var ti = 0;
  while ti < array.len(ty.args) {
    __check_known_type_arg(st, node, array.at(ty.args, ti));
    ti = ti + 1
  };
  null
};

let __ann_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ty<NodeType>)<int> {
  let base = __ann_type_base(st, ty);
  if ty.nullable == 1 { return __nullable(st, base) };
  base
};

let __option_rec = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let n<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>)<int> {
  if n.kind != K_REC { return 0 };
  if array.len(n.ys) == 2 and array.at(n.ys, 0) == "has" and array.at(n.ys, 1) == "value" {
    if __kind(st, array.at(n.xs, 0)) == K_INT { return 2 }
  };
  if array.len(n.ys) == 1 and array.at(n.ys, 0) == "has" {
    if __kind(st, array.at(n.xs, 0)) == K_INT { return 1 }
  };
  0
};

let __compat = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let a<int>, let b<int>, let depth<int>)<int> {
  if depth > 30 { return 1 };
  let ra = __resolve(st, a);
  let rb = __resolve(st, b);
  if ra == rb { return 1 };
  let na = vec.get(st.nodes, ra);
  let nb = vec.get(st.nodes, rb);
  let ka = na.kind;
  let kb = nb.kind;
  if ka == K_INT and kb == K_INT {
    return if na.a == nb.a { 1 } else { 0 }
  };
  if ka == K_FLOAT and kb == K_FLOAT {
    return if na.a == nb.a { 1 } else { 0 }
  };
  if ka == K_UNKNOWN or kb == K_UNKNOWN or ka == K_VAR or kb == K_VAR {
    return 1
  };
  if ka == K_NEWTYPE or kb == K_NEWTYPE {
    return 0
  };
  if ka == K_NULLABLE and kb == K_NULL { return 1 };
  if kb == K_NULLABLE and ka == K_NULL { return 1 };
  if ka == K_NULLABLE and __is_ref_kind(kb) == 1 {
    return __compat(st, na.a, rb, depth + 1)
  };
  if kb == K_NULLABLE and __is_ref_kind(ka) == 1 {
    return __compat(st, nb.a, ra, depth + 1)
  };
  if ka == K_NULLABLE and kb == K_NULLABLE {
    return __compat(st, na.a, nb.a, depth + 1)
  };
  if ka == K_OPTION and kb == K_REC {
    let ok = __option_rec(st, nb);
    if ok == 1 { return 1 };
    if ok == 2 { return __compat(st, na.a, array.at(nb.xs, 1), depth + 1) };
    return 0
  };
  if ka == K_REC and kb == K_OPTION {
    let ok = __option_rec(st, na);
    if ok == 1 { return 1 };
    if ok == 2 { return __compat(st, nb.a, array.at(na.xs, 1), depth + 1) };
    return 0
  };
  if ka == K_ENUM and kb == K_ENUM {
    var oka = 1;
    let va = na.xs;
    var i = 0;
    while i < array.len(va) {
      let rid = __resolve(st, array.at(va, i));
      let rn = vec.get(st.nodes, rid);
      let v = __enum_find_tag(st, nb, rn.a);
      if v < 0 { oka = 0 } else {
        let vn = vec.get(st.nodes, v);
        if __rec_exact_compat(st, vn, rn, depth) == 0 { oka = 0 }
      };
      i = i + 1
    };
    if oka == 1 { return 1 };
    let vb = nb.xs;
    i = 0;
    while i < array.len(vb) {
      let rid = __resolve(st, array.at(vb, i));
      let rn = vec.get(st.nodes, rid);
      let v = __enum_find_tag(st, na, rn.a);
      if v < 0 { return 0 };
      let vn = vec.get(st.nodes, v);
      if __rec_exact_compat(st, vn, rn, depth) == 0 { return 0 };
      i = i + 1
    };
    return 1
  };
  if ka == K_ENUM and kb == K_REC {
    if __enum_match_rec(st, na, rb, depth) >= 0 { return 1 };
    let xs0 = na.xs;
    var ii = 0;
    while ii < array.len(xs0) {
      let rid = __resolve(st, array.at(xs0, ii));
      if __compat(st, rid, rb, depth + 1) == 0 { return 0 };
      ii = ii + 1
    };
    return 1
  };
  if ka == K_REC and kb == K_ENUM {
    if __enum_match_rec(st, nb, ra, depth) >= 0 { return 1 };
    let xs1 = nb.xs;
    var ii = 0;
    while ii < array.len(xs1) {
      let rid = __resolve(st, array.at(xs1, ii));
      if __compat(st, ra, rid, depth + 1) == 0 { return 0 };
      ii = ii + 1
    };
    return 1
  };
  if ka != kb { return 0 };
  if ka == K_ARR {
    if __kind(st, na.a) == K_NULL or __kind(st, nb.a) == K_NULL { return 1 };
    return __compat(st, na.a, nb.a, depth + 1)
  };
  if ka == K_OPTION {
    return __compat(st, na.a, nb.a, depth + 1)
  };
  if ka == K_FN {
    if array.len(na.xs) != array.len(nb.xs) { return 0 };
    if __compat(st, na.a, nb.a, depth + 1) == 0 { return 0 };
    var i = 0;
    while i < array.len(na.xs) {
      if __compat(st, array.at(na.xs, i), array.at(nb.xs, i), depth + 1) == 0 {
        return 0
      };
      i = i + 1
    };
    return 1
  };
  if ka == K_REC {
    let la = array.len(na.xs);
    let lb = array.len(nb.xs);
    var ln = la;
    if lb < ln { ln = lb };
    var i = 0;
    while i < ln {
      if array.at(na.ys, i) != array.at(nb.ys, i) { return 0 };
      if __compat(st, array.at(na.xs, i), array.at(nb.xs, i), depth + 1) == 0 {
        return 0
      };
      i = i + 1
    };
    return 1
  };
  1
};

let __module_call_name = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let ctx<record[scopes:vec<map<str,int>>, ret:int]>, let callee<Node>, let mod_tid<int>)<str> {
  if callee.k == ast.K_FIELD {
    let recv = callee.recv;
    if recv.k == ast.K_SYM {
      let rt = __lookup(ctx, recv.name);
      if rt >= 0 and __resolve(st, rt) == __resolve(st, mod_tid) {
        return callee.name
      }
    }
  };
  ""
};

let __rec_call_fn = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>)<int> {
  let r = __resolve(st, tid);
  let n = vec.get(st.nodes, r);
  if n.kind != K_REC { return -1 };
  var i = 0;
  while i < array.len(n.ys) {
    if array.at(n.ys, i) == "__call" {
      let ft = __resolve(st, array.at(n.xs, i));
      if __kind(st, ft) == K_FN { return ft };
      return -1
    };
    i = i + 1
  };
  -1
};

let __adapt_lit = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let expr_node<Node>, let exp_tid<int>, let act_tid<int>)<int> {
  if expr_node.k == ast.K_INT and __kind(st, exp_tid) == K_INT {
    return __resolve(st, exp_tid)
  };
  if expr_node.k == ast.K_FLOAT and __kind(st, exp_tid) == K_FLOAT {
    return __resolve(st, exp_tid)
  };
  act_tid
};

let __coerce_to_fn = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let expr_node<Node>, let exp_tid<int>, let act_tid<int>)<int> {
  let adapted = __adapt_lit(st, expr_node, exp_tid, act_tid);
  if adapted != act_tid { return adapted };
  if __kind(st, exp_tid) != K_FN { return act_tid };
  if __kind(st, act_tid) != K_REC { return act_tid };
  let cfn = __rec_call_fn(st, act_tid);
  if cfn < 0 { return act_tid };
  map.put(st.auto_types, string.format("fc:{}:{}:{}:{}", [st.mod_name, expr_node.k, expr_node.line, expr_node.col]), [["1"]]);
  cfn
};

let __unify_hard = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<T>,  let a<int>,  let b<int>,  let what<str>)<int> {
  let ka = __kind(st, a);
  let kb = __kind(st, b);
  if __compat(st, a, b, 0) == 0 {
    var na_s = __tk_name(ka);
    var nb_s = __tk_name(kb);
    if ka == K_INT and kb == K_INT {
      na_s = __prim_name_i(vec.get(st.nodes, __resolve(st, a)).a);
      nb_s = __prim_name_i(vec.get(st.nodes, __resolve(st, b)).a)
    } else if ka == K_FLOAT and kb == K_FLOAT {
      na_s = __prim_name_f(vec.get(st.nodes, __resolve(st, a)).a);
      nb_s = __prim_name_f(vec.get(st.nodes, __resolve(st, b)).a)
    };
    __hard(st, node, string.format("type mismatch: {} ({} vs {})",
                                   [what, na_s, nb_s]))
  };
  __unify(st, node, a, b, what)
};

;; ── lambda 签名与预声明 ───────────────────────────────────────────────

let __pos_key = lmb (let node<T>)<str> {
  string.format("{}:{}", [node.line, node.col])
};

let __underlying = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>)<int> {
  var r = __resolve(st, tid);
  var guard = 0;
  while guard < 20 {
    let n = vec.get(st.nodes, r);
    if n.kind == K_NEWTYPE { r = __resolve(st, n.a) } else { return r };
    guard = guard + 1
  };
  r
};

let __check_type_bounds = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let bounds<arr<arr<NodeType>>>,  let args<vec<int>>)<int> {
  var ok = 1;
  var bi = 0;
  while bi < array.len(bounds) and bi < vec.len(args) {
    let bnd = array.at(bounds, bi);
    if array.len(bnd) > 0 {
      var bm = 0;
      var k = 0;
      while k < array.len(bnd) {
        bm = bm | __bound_mask(array.at(bnd, k));
        k = k + 1
      };
      let arg_tid = vec.get(args, bi);
      let ak = __kind(st, arg_tid);
      if ak != K_UNKNOWN and ak != K_VAR and __mask_ok(bm, ak) == 0 {
        __hard_plain(st, string.format("type mismatch: type argument {} violates generic bound", [bi]));
        ok = 0
      } else if ak == K_VAR {
        let anid = __resolve(st, arg_tid);
        let ann = vec.get(st.nodes, anid);
        if ann.strict != 0 and (ann.strict & bm) != ann.strict {
          __hard_plain(st, string.format("type mismatch: type argument {} violates generic bound", [bi]));
          ok = 0
        }
      }
    };
    bi = bi + 1
  };
  ok
};

;; 泛型约束类型集合 → kind 位掩码（用于显式 <T: <int,float>> 约束）。
let __bound_mask = lmb (let ty<NodeType>)<int> {
  if map.has(__concept_mask, ty.name) == 1 {
    return map.get(__concept_mask, ty.name)
  };
  if __int_sub_code(ty.name) >= 0 { return B_INT };
  if __float_sub_code(ty.name) >= 0 { return B_FLOAT };
  if ty.name == "str" { return B_STR };
  if ty.name == "null" { return B_NULL };
  if ty.name == "handle" { return B_HANDLE };
  if ty.name == "arr" { return B_ARR };
  if ty.name == "vec" { return B_REC };
  if ty.name == "wire" { return B_REC };
  if ty.name == "map" { return B_REC };
  if ty.name == "record" { return B_REC };
  if ty.name == "Option" { return B_OPTION };
  if ty.name == "fn" { return B_FN };
  B_REC
};

let __make_sig = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<record[k:int, line:int, col:int, params:arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>, body:record[k:int, line:int, col:int, body:arr<Node>], has_lmb:int, ret_types:arr<NodeType>?, generics:arr<str>, generic_bounds:arr<arr<NodeType>>]>)<int> {
  let gen_count = array.len(node.generics);
  var tp_key = "";
  var tp_map<map<str,int>> = map.new();
  if gen_count > 0 {
    tp_key = string.format("{}:{}:{}", [st.mod_name, node.line, node.col]);
    let existing = map.get(__tparam_cache, tp_key);
    if existing is null {
      var gi0 = 0;
      while gi0 < gen_count {
        let gv = __poly_var(st);
        let gv0n = vec.get(st.nodes, gv);
        gv0n.ys = [array.at(node.generics, gi0)];
        let bnd = array.at(node.generic_bounds, gi0);
        if array.len(bnd) > 0 {
          var bm = 0;
          let trv<vec<str>> = vec.new();
          var bi = 0;
          while bi < array.len(bnd) {
            let bt = array.at(bnd, bi);
            if map.has(__trait_decls, bt.name) == 1 {
              vec.push(trv, bt.name)
            } else {
              bm = bm | __bound_mask(bt)
            };
            bi = bi + 1
          };
          let gvn = vec.get(st.nodes, gv);
          gvn.b = bm;
          gvn.strict = bm;
          if vec.len(trv) > 0 {
            map.put(__tvar_traits, string.format("{}", [gv]), vec.to_array(trv))
          }
        };
        map.put(tp_map, array.at(node.generics, gi0), gv);
        gi0 = gi0 + 1
      };
      map.put(__tparam_cache, tp_key, tp_map)
    } else {
      tp_map = existing
    };
    vec.push(__tparam_active, tp_map)
  };
  let params<vec<int>> = vec.new();
  var annotated = 0;
  if node.ret_types is not null { st.mod_has_ann = 1 };
  var i = 0;
  var allowed_list<vec<arr<int>>> = vec.new();
  while i < array.len(node.params) {
    let p = array.at(node.params, i);
    let pts_v = p.types;
    if pts_v is not null {
      st.mod_has_ann = 1;
      let pts = pts_v;
      if array.len(pts) == 1 {
        annotated = 1;
        vec.push(params, __ann_type(st, array.at(pts, 0)));
        vec.push(allowed_list, [])
      } else if array.len(pts) > 1 {
        annotated = 1;
        vec.push(params, __poly_var(st));
        var al<vec<int>> = vec.new();
        var aj = 0;
        while aj < array.len(pts) {
          vec.push(al, __ann_type(st, array.at(pts, aj)));
          aj = aj + 1
        };
        vec.push(allowed_list, vec.to_array(al))
      } else {
        vec.push(params, __var(st));
        vec.push(allowed_list, [])
      }
    } else {
      vec.push(params, __var(st));
      vec.push(allowed_list, [])
    };
    i = i + 1
  };
  var ret<int> = 0;
  let rts_v = node.ret_types;
  if rts_v is not null {
    let rts = rts_v;
    if array.len(rts) == 1 {
      annotated = 1;
      ret = __ann_type(st, array.at(rts, 0))
    } else if array.len(rts) > 1 {
      ret = __poly_var(st)
    } else {
      ret = __var(st)
    }
  } else {
    ret = __var(st)
  };
  let id = __fn(st, vec.to_array(params), ret, 0);
  if gen_count > 0 {
    let gids<vec<int>> = vec.new();
    var gi1 = 0;
    while gi1 < gen_count {
      let gid = map.get(tp_map, array.at(node.generics, gi1));
      if gid != null { vec.push(gids, gid) } else { vec.push(gids, T_UNKNOWN) };
      gi1 = gi1 + 1
    };
    map.put(__fn_generics, string.format("{}", [id]), vec.to_array(gids));
    vec.pop(__tparam_active)
  };
  if annotated == 1 {
    let nd = vec.get(st.nodes, id);
    nd.strict = 1;
    nd.allowed = vec.to_array(allowed_list);
    if gen_count > 0 and map.has(st.fn_pos, string.format("{}", [id])) == 0 {
      let pkey = string.format("g:{}:{}:{}", [st.mod_name, node.line, node.col]);
      map.put(st.fn_pos, string.format("{}", [id]),
              record[ key: pkey, n: array.len(node.params) ])
    }
  } else if node.ret_types is null {
    let all_plain<vec<str>> = vec.new();
    var okp = 1;
    var pi2 = 0;
    while pi2 < array.len(node.params) {
      if array.at(node.params, pi2).types is not null { okp = 0 };
      pi2 = pi2 + 1
    };
    if okp == 1 and gen_count == 0 {
      let pkey = string.format("{}:{}:{}", [st.mod_name, node.line, node.col]);
      map.put(st.fn_pos, string.format("{}", [id]),
              record[ key: pkey, n: array.len(node.params) ])
    }
  };
  if gen_count > 0 and map.has(st.fn_pos, string.format("{}", [id])) == 0 {
    let gkey = string.format("g:{}:{}:{}", [st.mod_name, node.line, node.col]);
    map.put(st.fn_pos, string.format("{}", [id]),
            record[ key: gkey, n: array.len(node.params) ])
  };
  id
};

;; 块/模块入口的预声明：Let/Var 先建类型变量（递归/相互递归可见）；
;; `let x = lmb...` 预先造出箭头类型（参数/返回是变量，体内使用再约束）；
;; `let m = import(...)` 直接用已知模块记录类型。
let __predeclare = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let body<arr<Node>>)<null> {
  var i = 0;
  while i < array.len(body) {
    let s = array.at(body, i);
    if s.k == ast.K_LET or s.k == ast.K_VAR {
      let value = s.value;
      if value.k == ast.K_LAMBDA {
        let fn = __make_sig(st, value);
        map.put(st.sigs, __pos_key(value), fn);
        __declare(ctx, s.name, fn)
      } else if value.k == ast.K_IMPORT {
        let m = map.get(st.mods, value.module);
        if m == null { __declare(ctx, s.name, __var(st)) } else {
          __declare(ctx, s.name, m)
        }
      } else {
        __declare(ctx, s.name, __var(st))
      }
    };
    i = i + 1
  };
  null
};

;; ── 表达式分析 ────────────────────────────────────────────────────────

let __expr = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<Node>)<int> {
  st.stats.exprs = st.stats.exprs + 1;
  if node.k == ast.K_INT { return T_INT };
  if node.k == ast.K_FLOAT { return T_FLOAT };
  if node.k == ast.K_STR { return T_STR };
  if node.k == ast.K_NULL { return T_NULL };
  if node.k == ast.K_SYM {
    let t = __lookup(ctx, node.name);
    if t < 0 {
      __err_node(st, node, string.format("unbound symbol: {}", [node.name]));
      return T_UNKNOWN
    };
    return t
  };
  if node.k == ast.K_CALL { return __call(st, ctx, node) };
  if node.k == ast.K_INDEX { return __index(st, ctx, node) };
  if node.k == ast.K_FIELD { return __field(st, ctx, node) };
  if node.k == ast.K_UNARY { return __unary(st, ctx, node) };
  if node.k == ast.K_BINARY { return __binary(st, ctx, node) };
  if node.k == ast.K_LOGICAL {
    let l = __expr(st, ctx, node.l);
    let r = __expr(st, ctx, node.r);
    __need_mask(st, node, l, B_INT, "and/or operand");
    __need_mask(st, node, r, B_INT, "and/or operand");
    return T_INT
  };
  if node.k == ast.K_COMPARE { return __compare(st, ctx, node) };
  if node.k == ast.K_BLOCK { return __block(st, ctx, node) };
  if node.k == ast.K_IF { return __if(st, ctx, node) };
  if node.k == ast.K_WHILE { return __while(st, ctx, node) };
  if node.k == ast.K_FOR { return __for(st, ctx, node) };
  if node.k == ast.K_MATCH { return __match(st, ctx, node) };
  if node.k == ast.K_CAST {
    let xt = __expr(st, ctx, node.value);
    let target = node.type.name;
    let targ_t = __ann_type(st, node.type);
    let xt_eff = __underlying(st, xt);
    let xk = __kind(st, xt_eff);
    if __kind(st, targ_t) == K_NEWTYPE {
      let tn = vec.get(st.nodes, __resolve(st, targ_t));
      if xk != K_UNKNOWN and xk != K_VAR and __compat(st, xt_eff, tn.a, 0) == 0 {
        __hard(st, node, string.format("invalid cast from {} to {}", [__tk_name(xk), target]))
      };
      return targ_t
    };
    let cisub = __int_sub_code(target);
    let cfsub = __float_sub_code(target);
    if cisub >= 0 or cfsub >= 0 {
      if xk != K_UNKNOWN and xk != K_VAR and xk != K_INT and xk != K_FLOAT {
        __hard(st, node, string.format("invalid cast from {} to {}",
                                       [__tk_name(xk), target]))
      };
      if cisub == 0 { return T_INT };
      if cisub > 0 { return __new_node(st, K_INT, cisub, 0, [], []) };
      if cfsub == 0 { return T_FLOAT };
      return __new_node(st, K_FLOAT, cfsub, 0, [], [])
    };
    if target == "str" {
      if xk != K_UNKNOWN and xk != K_VAR and xk != K_STR and xk != K_NULL {
        __hard(st, node, string.format("invalid cast from {} to str", [__tk_name(xk)]))
      };
      return T_STR
    };
    if target == "handle" {
      if xk != K_UNKNOWN and xk != K_VAR and xk != K_HANDLE and xk != K_NULL {
        __hard(st, node, string.format("invalid cast from {} to handle", [__tk_name(xk)]))
      };
      return T_HANDLE
    };
    if target == "arr" {
      if xk != K_UNKNOWN and xk != K_VAR and xk != K_ARR and xk != K_NULL {
        __hard(st, node, string.format("invalid cast from {} to arr", [__tk_name(xk)]))
      };
      return __ann_type(st, node.type)
    };
    if target == "record" {
      if xk != K_UNKNOWN and xk != K_VAR and xk != K_REC and xk != K_NULL {
        __hard(st, node, string.format("invalid cast from {} to record", [__tk_name(xk)]))
      };
      return __ann_type(st, node.type)
    };
    return __ann_type(st, node.type)
  };
  if node.k == ast.K_LAMBDA { return __lambda(st, ctx, node) };
  if node.k == ast.K_RECORD { return __record(st, ctx, node) };
  if node.k == ast.K_ARRAY { return __array(st, ctx, node) };
  if node.k == ast.K_IMPORT {
    let m = map.get(st.mods, node.module);
    if m == null {
      __err_node(st, node, string.format("unknown module: {}", [node.module]));
      return T_UNKNOWN
    };
    return m
  };
  if node.k == ast.K_BIND_FUNC or node.k == ast.K_BIND_VALUE or node.k == ast.K_BIND_FIELD
     or node.k == ast.K_BIND_FIELD_SET or node.k == ast.K_BIND_DEREF or node.k == ast.K_BIND_DEREF_SET
     or node.k == ast.K_BIND_ALLOC {
    return __bind_type(st, node)
  };
  __err_node(st, node, string.format("typecheck: unhandled expr {}", [ast.kind_name(node.k)]));
  T_UNKNOWN
};

let __result_parts = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>)<record[ok:int, val_t:int, err_t:int]> {
  let r = __resolve(st, tid);
  let n = vec.get(st.nodes, r);
  if n.kind == K_ENUM {
    var has_ok = 0;
    var has_err = 0;
    var vt_e = -1;
    var et_e = -1;
    var vi = 0;
    while vi < array.len(n.ys) {
      let vnm = array.at(n.ys, vi);
      if vi < array.len(n.xs) {
        let vr = vec.get(st.nodes, __resolve(st, array.at(n.xs, vi)));
        if vnm == "Ok" and vr.kind == K_REC {
          has_ok = 1;
          var fi = 0;
          while fi < array.len(vr.ys) {
            if array.at(vr.ys, fi) == "value" { vt_e = array.at(vr.xs, fi) };
            fi = fi + 1
          }
        } else if vnm == "Err" and vr.kind == K_REC {
          has_err = 1;
          var fi = 0;
          while fi < array.len(vr.ys) {
            if array.at(vr.ys, fi) == "error" { et_e = array.at(vr.xs, fi) };
            fi = fi + 1
          }
        }
      };
      vi = vi + 1
    };
    if has_ok == 1 and has_err == 1 {
      return record[ok: 1, val_t: vt_e, err_t: et_e]
    };
    return record[ok: 0, val_t: -1, err_t: -1]
  };
  if n.kind != K_REC { return record[ok: 0, val_t: -1, err_t: -1] };
  var has_k = 0;
  var vt = -1;
  var et = -1;
  var i = 0;
  let ny = array.len(n.ys);
  while i < ny {
    let fnm = array.at(n.ys, i);
    if fnm == "k" { has_k = 1 }
    else if fnm == "value" { vt = array.at(n.xs, i) }
    else if fnm == "error" { et = array.at(n.xs, i) }
    else { return record[ok: 0, val_t: -1, err_t: -1] };
    i = i + 1
  };
  if has_k == 1 and (vt >= 0 or et >= 0) {
    return record[ok: 1, val_t: vt, err_t: et]
  };
  record[ok: 0, val_t: -1, err_t: -1]
};

let __binary = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, op:str, l:Node, r:Node]>)<int> {
  let op = node.op;
  if op == "??" {
    let lt = __expr(st, ctx, node.l);
    let lr = __resolve(st, lt);
    let ln = vec.get(st.nodes, lr);
    let co_key = string.format("co:{}:{}:{}", [st.mod_name, node.line, node.col]);
    var unwrapped = T_UNKNOWN;
    var mode = "";
    let rp = __result_parts(st, lr);
    if ln.kind == K_OPTION {
      unwrapped = ln.a;
      mode = "opt"
    } else if rp.ok == 1 {
      unwrapped = if rp.val_t >= 0 { rp.val_t } else { T_UNKNOWN };
      mode = "res"
    } else if ln.kind == K_NULLABLE {
      unwrapped = ln.a;
      mode = "null"
    } else if ln.b != 0 and (ln.b & B_NULL) != 0 {
      unwrapped = lr;
      mode = "null"
    } else if ln.kind == K_UNKNOWN or ln.kind == K_VAR {
      unwrapped = T_UNKNOWN;
      mode = "opt"
    } else {
      __hard(st, node, "type mismatch: coalesce operator requires Option<T>, T!E (Result), or nullable T?");
      return T_UNKNOWN
    };
    let cr<arr<str>> = [mode];
    map.put(st.auto_types, co_key, [cr]);
    if node.r.k == ast.K_RETURN {
      __stmt(st, ctx, node.r);
      return unwrapped
    };
    let rt = __expr(st, ctx, node.r);
    if unwrapped != T_UNKNOWN {
      if st.strict > 0 {
        __unify_hard(st, node, unwrapped, rt, "coalesce fallback")
      } else {
        __unify(st, node, unwrapped, rt, "coalesce fallback")
      }
    };
    return unwrapped
  };
  let lt = __expr(st, ctx, node.l);
  let rt = __expr(st, ctx, node.r);
  if op == "<|" {
    let lr = __resolve(st, lt);
    let ln = vec.get(st.nodes, lr);
    let tnm = __type_name(st, lr, 0);
    let sk_key = string.format("sk:{}:{}:{}", [st.mod_name, node.line, node.col]);
    ;; wire<T>: ring buffer buf (arr<T>) + head (int) + len (int)
    if ln.kind == K_REC and array.len(ln.ys) == 3
       and array.at(ln.ys, 0) == "buf" and array.at(ln.ys, 1) == "head"
       and array.at(ln.ys, 2) == "len" {
      let bn = vec.get(st.nodes, __resolve(st, array.at(ln.xs, 0)));
      if bn.kind == K_ARR {
        if st.strict > 0 {
          __unify_hard(st, node, bn.a, rt, "wire '<|' item")
        } else {
          __unify(st, node, bn.a, rt, "wire '<|' item")
        }
      };
      let r0<arr<str>> = ["wire"];
      map.put(st.auto_types, sk_key, [r0]);
      return lr
    };
    let sk_res = __find_trait_impl_d(st, "Sink", lr, 0);
    if sk_res.ok == 1 {
      let imp = sk_res.imp;
      if map.has(imp, "push") == 1 {
        let pf = map.get(imp, "push");
        let pfn = vec.get(st.nodes, __resolve(st, pf));
        if pfn.kind == K_FN and array.len(pfn.xs) == 2 {
          if st.strict > 0 {
            __unify_hard(st, node, array.at(pfn.xs, 0), lr, "Sink.push self");
            __unify_hard(st, node, array.at(pfn.xs, 1), rt, "Sink.push item")
          } else {
            __unify(st, node, array.at(pfn.xs, 0), lr, "Sink.push self");
            __unify(st, node, array.at(pfn.xs, 1), rt, "Sink.push item")
          };
          let r0<arr<str>> = ["trait", sk_res.key_suffix];
          map.put(st.auto_types, sk_key, [r0]);
          return pfn.a
        }
      }
    };
    if ln.kind == K_REC {
      ;; vec<T>: blocks + size
      if array.len(ln.ys) == 2
         and array.at(ln.ys, 0) == "blocks" and array.at(ln.ys, 1) == "size" {
        let blks = __resolve(st, array.at(ln.xs, 0));
        let blks_n = vec.get(st.nodes, blks);
        if blks_n.kind == K_ARR {
          let blk = __resolve(st, blks_n.a);
          let blk_n = vec.get(st.nodes, blk);
          if blk_n.kind == K_ARR {
            if st.strict > 0 {
              __unify_hard(st, node, blk_n.a, rt, "vec '<|' item")
            } else {
              __unify(st, node, blk_n.a, rt, "vec '<|' item")
            }
          }
        };
        let r0<arr<str>> = ["vec"];
        map.put(st.auto_types, sk_key, [r0]);
        return lr
      };
      ;; set<T> (map<T, int>): keys + vals + slots + size
      if array.len(ln.ys) == 4
         and array.at(ln.ys, 0) == "keys" and array.at(ln.ys, 1) == "vals"
         and array.at(ln.ys, 2) == "slots" and array.at(ln.ys, 3) == "size" {
        let vals_t = __resolve(st, array.at(ln.xs, 1));
        let vals_n = vec.get(st.nodes, vals_t);
        if vals_n.kind == K_ARR and __kind(st, vals_n.a) == K_INT {
          let keys_t = __resolve(st, array.at(ln.xs, 0));
          let keys_n = vec.get(st.nodes, keys_t);
          if keys_n.kind == K_ARR {
            if st.strict > 0 {
              __unify_hard(st, node, keys_n.a, rt, "set '<|' item")
            } else {
              __unify(st, node, keys_n.a, rt, "set '<|' item")
            }
          };
          let r0<arr<str>> = ["set"];
          map.put(st.auto_types, sk_key, [r0]);
          return lr
        }
      };
      ;; Flow<Ctx, E> / PureFlow<Ctx>: names + steps + hooks + __call
      if array.len(ln.ys) == 4
         and array.at(ln.ys, 0) == "names" and array.at(ln.ys, 1) == "steps"
         and array.at(ln.ys, 2) == "hooks" and array.at(ln.ys, 3) == "__call" {
        let cf_id = __resolve(st, array.at(ln.xs, 3));
        let cf_n = vec.get(st.nodes, cf_id);
        if cf_n.kind == K_FN and array.len(cf_n.xs) == 1 {
          let r_coerced = __coerce_to_fn(st, node.r, cf_id, rt);
          let ret_n = vec.get(st.nodes, __resolve(st, cf_n.a));
          var is_res_wf = 0;
          if ret_n.kind == K_ENUM and array.len(ret_n.ys) == 2 {
            if array.at(ret_n.ys, 0) == "Ok" and array.at(ret_n.ys, 1) == "Err" {
              is_res_wf = 1
            }
          };
          if st.strict > 0 {
            __unify_hard(st, node, cf_id, r_coerced, "flow '<|' step")
          } else {
            __unify(st, node, cf_id, r_coerced, "flow '<|' step")
          };
          if is_res_wf == 1 {
            let r0<arr<str>> = ["flow"];
            map.put(st.auto_types, sk_key, [r0])
          } else {
            let r0<arr<str>> = ["pure_flow"];
            map.put(st.auto_types, sk_key, [r0])
          };
          return lr
        }
      }
    };
    let bad_nm = if tnm == "" { __tk_name(ln.kind) } else { tnm };
    __hard(st, node, string.format("type mismatch: type '{}' does not implement Sink for '<|'", [bad_nm]));
    return T_UNKNOWN
  };
  if op == "+" or op == "-" or op == "*" or op == "/" {
    let lk = __kind(st, lt);
    let rk = __kind(st, rt);
    if lk == K_NEWTYPE or rk == K_NEWTYPE {
      if lk == K_NEWTYPE and rk == K_NEWTYPE and __resolve(st, lt) == __resolve(st, rt) {
        let uk = __kind(st, __underlying(st, lt));
        if uk == K_INT or uk == K_FLOAT { return lt };
        __hard(st, node, "type mismatch: arithmetic operand (newtype underlying)");
        return T_UNKNOWN
      };
      __hard(st, node, "type mismatch: arithmetic operand (newtype mismatch)");
      return T_UNKNOWN
    };
    __need_mask(st, node, lt, B_NUM, "arithmetic operand");
    __need_mask(st, node, rt, B_NUM, "arithmetic operand");
    if lk == K_VAR and __node(st, lt).poly == 1 { return lt };
    if rk == K_VAR and __node(st, rt).poly == 1 { return rt };
    let out = __var(st);
    __rule(st, "arith", op, lt, rt, out);
    return out
  };
  __need_mask(st, node, lt, B_INT, op);
  __need_mask(st, node, rt, B_INT, op);
  T_INT
};

let __unary = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, op:str, x:Node]>)<int> {
  let xt = __expr(st, ctx, node.x);
  let op = node.op;
  if op == "-" {
    if __kind(st, xt) == K_NEWTYPE {
      let uk = __kind(st, __underlying(st, xt));
      if uk == K_INT or uk == K_FLOAT { return xt };
      __hard(st, node, "type mismatch: unary - (newtype underlying)");
      return T_UNKNOWN
    };
    __need_mask(st, node, xt, B_NUM, "unary -");
    return xt
  };
  __need_mask(st, node, xt, B_INT, op);
  T_INT
};

let __compare = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, op:str, l:Node, r:Node]>)<int> {
  let lt = __expr(st, ctx, node.l);
  let rt = __expr(st, ctx, node.r);
  let op = node.op;
  if op == "==" or op == "!=" or op == "is" or op == "is not" {
    let kl = __kind(st, lt);
    let kr = __kind(st, rt);
    if kl == K_NEWTYPE or kr == K_NEWTYPE {
      if kl == K_NEWTYPE and kr == K_NEWTYPE and __resolve(st, lt) == __resolve(st, rt) {
        return T_INT
      };
      __hard(st, node, "type mismatch: compare (newtype mismatch)");
      return T_INT
    };
    if st.strict > 0 and kl != K_UNKNOWN and kl != K_VAR
       and kr != K_UNKNOWN and kr != K_VAR and kl != kr {
      var ok = 0;
      if (kl == K_INT and kr == K_FLOAT) or (kl == K_FLOAT and kr == K_INT) { ok = 1 };
      if kl == K_NULL or kr == K_NULL { ok = 1 };
      if kl == K_NULLABLE or kr == K_NULLABLE { ok = 1 };
      if ok == 0 {
        __hard(st, node, string.format("type mismatch: compare ({} vs {})",
                                       [__tk_name(kl), __tk_name(kr)]))
      }
    };
    return T_INT
  };
  if op == "in" or op == "not in" {
    __need_mask(st, node, rt, B_ARR, "in");
    let rk = __kind(st, rt);
    if rk == K_ARR and st.strict > 0 {
      let ek = __kind(st, __elem_type(st, rt));
      let lk = __kind(st, lt);
      if lk != K_VAR and lk != K_UNKNOWN and ek != K_VAR and ek != K_UNKNOWN {
        if ek == K_NULL or lk == K_NULL {
          if ek == K_NULL and lk != K_NULL {
            __hard(st, node, string.format("type mismatch: in element ({} vs {})",
                                           [__tk_name(lk), __tk_name(ek)]))
          }
        } else if lk != ek and not ((lk == K_INT and ek == K_FLOAT)
                                    or (lk == K_FLOAT and ek == K_INT)) {
          if __compat(st, lt, __elem_type(st, rt), 0) == 0 {
            __hard(st, node, string.format("type mismatch: in element ({} vs {})",
                                           [__tk_name(lk), __tk_name(ek)]))
          }
        }
      }
    };
    return T_INT
  };
  ;; < <= > >=：数值或 str。
  let kl = __kind(st, lt);
  let kr = __kind(st, rt);
  if kl == K_NEWTYPE or kr == K_NEWTYPE {
    if kl == K_NEWTYPE and kr == K_NEWTYPE and __resolve(st, lt) == __resolve(st, rt) {
      let uk = __kind(st, __underlying(st, lt));
      if uk == K_INT or uk == K_FLOAT or uk == K_STR { return T_INT }
    };
    __hard(st, node, "type mismatch: compare (newtype mismatch)");
    return T_INT
  };
  if kl == K_STR or kr == K_STR {
    __need_mask(st, node, lt, B_STR, op);
    __need_mask(st, node, rt, B_STR, op);
  } else if kl == K_INT or kr == K_INT or kl == K_FLOAT or kr == K_FLOAT {
    __need_mask(st, node, lt, B_NUM, op);
    __need_mask(st, node, rt, B_NUM, op);
  };
  T_INT
};

let __index = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, recv:Node, index:Node]>)<int> {
  let recv = __expr(st, ctx, node.recv);
  let idx = __expr(st, ctx, node.index);
  __need_mask(st, node, idx, B_INT, "index");
  __need_mask(st, node, recv, B_STR | B_ARR, "index receiver");
  let rk = __kind(st, recv);
  if rk == K_ARR { return __elem_type(st, recv) };
  if rk == K_STR { return T_INT };
  let out = __var(st);
  __rule(st, "at", "[]", recv, idx, out);
  out
};

let __field = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, recv:Node, name:str]>)<int> {
  st.stats.fields = st.stats.fields + 1;
  let recv = __expr(st, ctx, node.recv);
  let r = __resolve(st, recv);
  let n = vec.get(st.nodes, r);
  if n.kind == K_ENUM {
    let xs = n.xs;
    var ft = -1;
    var ok = 1;
    var vi = 0;
    while vi < array.len(xs) {
      let rid = __resolve(st, array.at(xs, vi));
      let rn = vec.get(st.nodes, rid);
      if rn.kind != K_REC { ok = 0 } else {
        var j = 0;
        var found = 0;
        while j < array.len(rn.ys) {
          if array.at(rn.ys, j) == node.name {
            if ft < 0 { ft = array.at(rn.xs, j) };
            found = 1;
            j = array.len(rn.ys)
          } else {
            j = j + 1
          }
        };
        if found == 0 { ok = 0 }
      };
      vi = vi + 1
    };
    if ok == 1 and ft >= 0 { return ft };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: record has no field '{}'", [node.name]))
    };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if n.kind == K_OPTION {
    if node.name == "has" { return T_INT };
    if node.name == "value" { return n.a };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: Option has no field '{}'", [node.name]))
    };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if n.kind == K_REC {
    let names = n.ys;
    var i = 0;
    while i < array.len(names) {
      if array.at(names, i) == node.name {
        map.put(st.fmap, string.format("{}:{}:{}",
                                       [st.mod_name, node.line, node.col]), i);
        return array.at(n.xs, i)
      };
      i = i + 1
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: record has no field '{}'", [node.name]))
    };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  if n.kind == K_VAR {
    __constrain(st, r, B_REC, node, "field receiver");
    vec.push(st.pending_fields,
             record[ recv: r, name: node.name, mod: st.mod_name,
                     line: node.line, col: node.col ]);
    return T_UNKNOWN
  };
  if n.kind == K_UNKNOWN { return T_UNKNOWN };
  if st.strict > 0 {
    __hard(st, node, string.format("type mismatch: field receiver ({})", [__tk_name(n.kind)]))
  };
  __bump_mismatch(st);
  T_UNKNOWN
};

let __record = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, fields:arr<record[name:str, value:Node, line:int, col:int]>]>)<int> {
  let names<vec<str>> = vec.new();
  let types<vec<int>> = vec.new();
  var i = 0;
  while i < array.len(node.fields) {
    let f = array.at(node.fields, i);
    vec.push(names, f.name);
    vec.push(types, __expr(st, ctx, f.value));
    i = i + 1
  };
  let rid = __rec(st, vec.to_array(names), vec.to_array(types));
  i = 0;
  while i < array.len(node.fields) {
    let f = array.at(node.fields, i);
    if f.name == "k" {
      let tag = __const_int(st, ctx, f.value);
      if tag >= 0 {
        let rn = vec.get(st.nodes, rid);
        rn.a = tag
      }
    };
    i = i + 1
  };
  rid
};

let __array = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, elements:arr<Node>]>)<int> {
  let elems = node.elements;
  if array.len(elems) == 0 {
    return __arr(st, T_UNKNOWN)
  };
  let first = __expr(st, ctx, array.at(elems, 0));
  var acc = first;
  var i = 1;
  while i < array.len(elems) {
    let t = __expr(st, ctx, array.at(elems, i));
    acc = __join(st, acc, t);
    i = i + 1
  };
  __arr(st, acc)
};

let __rec_field_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let rid<int>, let field<str>)<int> {
  let r = __resolve(st, rid);
  let n = vec.get(st.nodes, r);
  if n.kind != K_REC { return T_UNKNOWN };
  var i = 0;
  while i < array.len(n.ys) {
    if array.at(n.ys, i) == field { return array.at(n.xs, i) };
    i = i + 1
  };
  T_UNKNOWN
};

let __elem_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>)<int> {
  let r = __resolve(st, tid);
  let n = vec.get(st.nodes, r);
  if n.kind == K_ARR { return n.a };
  __var(st)
};

let __map_new_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<int> {
  let k = __var(st);
  let v = __var(st);
  let names = ["keys", "vals", "slots", "size"];
  let types = [__arr(st, k), __arr(st, v), __arr(st, T_INT), T_INT];
  __rec(st, names, types)
};

;; 返回 -1 表示不是 map 模块调用；否则返回类型 id。
let __map_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.map_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.map_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  if name == "new" and argc == 0 { return __map_new_type(st) };
  if name == "len" and argc == 1 {
    __expr(st, ctx, array.at(node.args, 0));
    return T_INT
  };
  if name == "keys" and argc == 1 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let kt = __elem_type(st, __rec_field_type(st, mt, "keys"));
    return __arr(st, kt)
  };
  if name == "values" and argc == 1 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let vt = __elem_type(st, __rec_field_type(st, mt, "vals"));
    return __arr(st, vt)
  };
  if (name == "is_empty" or name == "clear") and argc == 1 {
    __expr(st, ctx, array.at(node.args, 0));
    if name == "is_empty" { return T_INT };
    return T_NULL
  };
  if name == "clone" and argc == 1 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    __expr(st, ctx, array.at(node.args, 0));
    return mt
  };
  if name == "extend" and argc == 2 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let ot = __expr(st, ctx, array.at(node.args, 1));
    __expr(st, ctx, array.at(node.args, 0));
    __expr(st, ctx, array.at(node.args, 1));
    return T_NULL
  };
  if (name == "get" or name == "get_opt" or name == "has" or name == "remove" or name == "remove_opt") and argc == 2 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let kt = __elem_type(st, __rec_field_type(st, mt, "keys"));
    let vt = __elem_type(st, __rec_field_type(st, mt, "vals"));
    let karg = __expr(st, ctx, array.at(node.args, 1));
    let kk = __kind(st, kt);
    if kk == K_VAR or kk == K_UNKNOWN {
      __unify(st, node, kt, karg, "map key")
    } else {
      __unify_hard(st, node, kt, karg, "map key")
    };
    if name == "get" { return vt };
    if name == "get_opt" or name == "remove_opt" { return __option(st, vt) };
    if name == "has" { return T_INT };
    return T_NULL
  };
  if name == "get_or" and argc == 3 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let kt = __elem_type(st, __rec_field_type(st, mt, "keys"));
    let vt = __elem_type(st, __rec_field_type(st, mt, "vals"));
    let karg = __expr(st, ctx, array.at(node.args, 1));
    let darg = __expr(st, ctx, array.at(node.args, 2));
    let kk = __kind(st, kt);
    if kk == K_VAR or kk == K_UNKNOWN {
      __unify(st, node, kt, karg, "map key")
    } else {
      __unify_hard(st, node, kt, karg, "map key")
    };
    let vk = __kind(st, vt);
    if vk == K_VAR or vk == K_UNKNOWN {
      __unify(st, node, vt, darg, "map default")
    } else {
      __unify_hard(st, node, vt, darg, "map default")
    };
    return vt
  };
  if name == "put_if_absent" and argc == 3 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let kt = __elem_type(st, __rec_field_type(st, mt, "keys"));
    let vt = __elem_type(st, __rec_field_type(st, mt, "vals"));
    let karg = __expr(st, ctx, array.at(node.args, 1));
    let varg = __expr(st, ctx, array.at(node.args, 2));
    let kk = __kind(st, kt);
    if kk == K_VAR or kk == K_UNKNOWN {
      __unify(st, node, kt, karg, "map key")
    } else {
      __unify_hard(st, node, kt, karg, "map key")
    };
    let vk = __kind(st, vt);
    if vk == K_VAR or vk == K_UNKNOWN {
      __unify(st, node, vt, varg, "map value")
    } else {
      __unify_hard(st, node, vt, varg, "map value")
    };
    return T_INT
  };
  if name == "put" and argc == 3 {
    let mt = __expr(st, ctx, array.at(node.args, 0));
    let kt = __elem_type(st, __rec_field_type(st, mt, "keys"));
    let vt = __elem_type(st, __rec_field_type(st, mt, "vals"));
    let karg = __expr(st, ctx, array.at(node.args, 1));
    let varg = __expr(st, ctx, array.at(node.args, 2));
    let kk = __kind(st, kt);
    if kk == K_VAR or kk == K_UNKNOWN {
      __unify(st, node, kt, karg, "map key")
    } else {
      __unify_hard(st, node, kt, karg, "map key")
    };
    let vk = __kind(st, vt);
    if vk == K_VAR or vk == K_UNKNOWN {
      __unify(st, node, vt, varg, "map value")
    } else {
      __unify_hard(st, node, vt, varg, "map value")
    };
    return T_NULL
  };
  -1
};

let __rec_field_index = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let rid<int>, let field<str>)<int> {
  let r = __resolve(st, rid);
  let n = vec.get(st.nodes, r);
  if n.kind != K_REC { return -1 };
  var i = 0;
  while i < array.len(n.ys) {
    if array.at(n.ys, i) == field { return i };
    i = i + 1
  };
  -1
};

let __record_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.record_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.record_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  if name == "keys" and argc == 1 {
    __expr(st, ctx, array.at(node.args, 0));
    return __arr(st, T_STR)
  };
  if name == "has_field" and argc == 2 {
    __expr(st, ctx, array.at(node.args, 0));
    __expr(st, ctx, array.at(node.args, 1));
    return T_INT
  };
  if (name == "field" or name == "set_field") and (argc == 2 or argc == 3) {
    let rv = __expr(st, ctx, array.at(node.args, 0));
    let karg = array.at(node.args, 1);
    let kt = __expr(st, ctx, karg);
    __need_mask(st, node, kt, B_STR, "record key");
    if name == "field" {
      if karg.k != ast.K_STR { return T_UNKNOWN };
      let idx = __rec_field_index(st, rv, karg.val);
      if idx < 0 {
        let n = vec.get(st.nodes, __resolve(st, rv));
        if n.kind == K_REC {
          __hard(st, node, string.format("type mismatch: record has no field '{}'", [karg.val]))
        };
        return T_UNKNOWN
      };
      return __rec_field_type(st, rv, karg.val)
    } else {
      let varg = __expr(st, ctx, array.at(node.args, 2));
      if karg.k != ast.K_STR { return T_NULL };
      let idx = __rec_field_index(st, rv, karg.val);
      if idx < 0 {
        let n = vec.get(st.nodes, __resolve(st, rv));
        if n.kind == K_REC {
          __hard(st, node, string.format("type mismatch: record has no field '{}'", [karg.val]))
        }
      } else {
        __unify_hard(st, node, __rec_field_type(st, rv, karg.val), varg,
                     string.format("field '{}'", [karg.val]))
      };
      return T_NULL
    }
  };
  -1
};

let __is_arr_kind = lmb (let k<int>)<int> { if k == K_ARR { 1 } else { 0 } };

let __array_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.array_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.array_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  if name == "len" and argc == 1 {
    let t = __expr(st, ctx, array.at(node.args, 0));
    __need_mask(st, node, t, B_STR | B_ARR | B_REC, "len argument");
    return T_INT
  };
  if name == "filled" and argc == 2 {
    let nt = __expr(st, ctx, array.at(node.args, 0));
    let vt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, nt, B_INT, "filled size");
    return __arr(st, vt)
  };
  if name == "at" and argc == 2 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, it, B_INT, "index");
    let k = __kind(st, rt2);
    if k == K_ARR { return __elem_type(st, rt2) };
    if k == K_STR { return T_INT };
    if k == K_VAR or k == K_UNKNOWN { return T_UNKNOWN };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return T_UNKNOWN
  };
  if name == "at_opt" and argc == 2 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, it, B_INT, "index");
    let k = __kind(st, rt2);
    if k == K_ARR { return __option(st, __elem_type(st, rt2)) };
    if k == K_STR { return __option(st, T_INT) };
    if k == K_VAR or k == K_UNKNOWN { return __option(st, __var(st)) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __option(st, __var(st))
  };
  if name == "is_empty" and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k != K_ARR and k != K_STR and k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_INT
  };
  if name == "reverse" and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k != K_ARR and k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_NULL
  };
  if name == "sort" and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k != K_ARR and k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_NULL
  };
  if name == "swap" and argc == 3 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let jt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "array swap index");
    __need_mask(st, node, jt, B_INT, "array swap index");
    let k = __kind(st, rt2);
    if k != K_ARR and k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_NULL
  };
  if name == "fill" and argc == 2 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let vt = __expr(st, ctx, array.at(node.args, 1));
    let k = __kind(st, rt2);
    if k == K_ARR {
      if st.strict > 0 {
        __unify_hard(st, node, __elem_type(st, rt2), vt, "array fill element")
      } else {
        __unify(st, node, __elem_type(st, rt2), vt, "array fill element")
      }
    } else if k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_NULL
  };
  if (name == "first" or name == "last") and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k == K_ARR { return __elem_type(st, rt2) };
    if k == K_STR { return T_INT };
    if k == K_VAR or k == K_UNKNOWN { return __var(st) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __var(st)
  };
  if name == "concat" and argc == 2 {
    let at = __expr(st, ctx, array.at(node.args, 0));
    let bt = __expr(st, ctx, array.at(node.args, 1));
    let ka = __kind(st, at);
    let kb = __kind(st, bt);
    if ka == K_ARR and kb == K_ARR {
      let et = __elem_type(st, at);
      let ek = __kind(st, et);
      var r = et;
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        r = __unify_hard(st, node, et, __elem_type(st, bt), "array concat element")
      } else {
        r = __unify(st, node, et, __elem_type(st, bt), "array concat element")
      };
      return __arr(st, r)
    };
    if (ka == K_VAR or ka == K_UNKNOWN) and (kb == K_VAR or kb == K_UNKNOWN) {
      return __arr(st, __var(st))
    };
    if ka == K_ARR { return at };
    if kb == K_ARR { return bt };
    if st.strict > 0 { __hard(st, node, "type mismatch: concat receiver") };
    return __arr(st, __var(st))
  };
  if (name == "find_opt" or name == "find_last_opt") and argc == 2 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    let k = __kind(st, rt2);
    if k == K_ARR {
      if st.strict > 0 {
        __unify_hard(st, node, __elem_type(st, rt2), xt, "array find element")
      } else {
        __unify(st, node, __elem_type(st, rt2), xt, "array find element")
      };
      return __option(st, __elem_type(st, rt2))
    };
    if k == K_STR {
      __need_mask(st, node, xt, B_INT, "str find element");
      return __option(st, T_INT)
    };
    if k == K_VAR or k == K_UNKNOWN { return __option(st, __var(st)) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __option(st, __var(st))
  };
  if (name == "sum" or name == "product") and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k == K_ARR { return __elem_type(st, rt2) };
    if k == K_VAR or k == K_UNKNOWN { return __var(st) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __var(st)
  };
  if (name == "min" or name == "max") and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k == K_ARR { return __elem_type(st, rt2) };
    if k == K_VAR or k == K_UNKNOWN { return __var(st) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __var(st)
  };
  if (name == "sorted" or name == "reversed" or name == "unique") and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k == K_ARR { return rt2 };
    if k == K_VAR or k == K_UNKNOWN { return __arr(st, __var(st)) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __arr(st, __var(st))
  };
  if name == "copy" and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k == K_ARR { return rt2 };
    if k == K_VAR or k == K_UNKNOWN { return __arr(st, __var(st)) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __arr(st, __var(st))
  };
  if name == "count" and argc == 2 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    let k = __kind(st, rt2);
    if k == K_ARR {
      if st.strict > 0 {
        __unify_hard(st, node, __elem_type(st, rt2), xt, "array count element")
      } else {
        __unify(st, node, __elem_type(st, rt2), xt, "array count element")
      }
    } else if k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_INT
  };
  if (name == "index_of" or name == "last_index_of" or name == "contains") and argc == 2 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    let k = __kind(st, rt2);
    if k == K_ARR {
      if st.strict > 0 {
        __unify_hard(st, node, __elem_type(st, rt2), xt, "array search element")
      } else {
        __unify(st, node, __elem_type(st, rt2), xt, "array search element")
      }
    } else if k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_INT
  };
  if (name == "first_opt" or name == "last_opt") and argc == 1 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let k = __kind(st, rt2);
    if k == K_ARR { return __option(st, __elem_type(st, rt2)) };
    if k == K_STR { return __option(st, T_INT) };
    if k == K_VAR or k == K_UNKNOWN { return __option(st, __var(st)) };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return __option(st, __var(st))
  };
  if name == "get_or" and argc == 3 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let dt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "index");
    let k = __kind(st, rt2);
    if k == K_ARR {
      let et = __elem_type(st, rt2);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, dt, "array default")
      } else {
        __unify(st, node, et, dt, "array default")
      };
      return et
    };
    if k == K_STR {
      if st.strict > 0 {
        __unify_hard(st, node, T_INT, dt, "array default")
      } else {
        __unify(st, node, T_INT, dt, "array default")
      };
      return T_INT
    };
    if k == K_VAR or k == K_UNKNOWN { return dt };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) };
    return dt
  };
  if name == "set_at" and argc == 3 {
    let rt2 = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let vt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "index");
    let k = __kind(st, rt2);
    if k == K_ARR {
      if st.strict > 0 {
        __unify_hard(st, node, __elem_type(st, rt2), vt, "array element")
      } else {
        __unify(st, node, __elem_type(st, rt2), vt, "array element")
      }
    } else if k != K_VAR and k != K_UNKNOWN {
      if st.strict > 0 { __hard(st, node, string.format("type mismatch: index receiver ({})", [__tk_name(k)])) }
    };
    return T_NULL
  };
  if name == "slice" and argc == 3 {
    let xt = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    let tt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, ft, B_INT, "slice from");
    __need_mask(st, node, tt, B_INT, "slice to");
    let k = __kind(st, xt);
    if k == K_ARR { return xt };
    if k == K_STR { return T_STR };
    if k == K_VAR or k == K_UNKNOWN { return T_UNKNOWN };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: slice receiver ({})", [__tk_name(k)])) };
    return T_UNKNOWN
  };
  if name == "grow" and argc == 2 {
    let at = __expr(st, ctx, array.at(node.args, 0));
    let nt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, nt, B_INT, "grow size");
    let k = __kind(st, at);
    if k == K_ARR { return at };
    if k == K_VAR or k == K_UNKNOWN { return T_UNKNOWN };
    if st.strict > 0 { __hard(st, node, string.format("type mismatch: grow receiver ({})", [__tk_name(k)])) };
    return T_UNKNOWN
  };
  -1
};

let __type_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.type_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.type_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  if name == "type_of" and argc == 1 {
    __expr(st, ctx, array.at(node.args, 0));
    return T_STR
  };
  if (name == "to_float" or name == "to_int") and argc == 1 {
    let t = __expr(st, ctx, array.at(node.args, 0));
    __need_mask(st, node, t, B_NUM, name);
    if name == "to_float" { return T_FLOAT };
    return T_INT
  };
  if (name == "is_int" or name == "is_float" or name == "is_str" or name == "is_arr" or name == "is_rec" or name == "is_null" or name == "is_function" or name == "is_num" or name == "is_handle") and argc == 1 {
    __expr(st, ctx, array.at(node.args, 0));
    return T_INT
  };
  -1
};

let __string_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.string_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.string_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  let av<vec<int>> = vec.new();
  var i = 0;
  while i < argc {
    vec.push(av, __expr(st, ctx, array.at(node.args, i)));
    i = i + 1
  };
  if name == "format" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "format template");
    __need_mask(st, node, vec.get(av, 1), B_ARR, "format args");
    return T_STR
  };
  if name == "join" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_ARR, "join array");
    __need_mask(st, node, vec.get(av, 1), B_STR, "join separator");
    return T_STR
  };
  if name == "find" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "find haystack");
    __need_mask(st, node, vec.get(av, 1), B_STR, "find needle");
    __need_mask(st, node, vec.get(av, 2), B_INT, "find start");
    return T_INT
  };
  if name == "find_opt" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "find_opt haystack");
    __need_mask(st, node, vec.get(av, 1), B_STR, "find_opt needle");
    __need_mask(st, node, vec.get(av, 2), B_INT, "find_opt start");
    return __option(st, T_INT)
  };
  if (name == "starts_with" or name == "ends_with" or name == "contains" or name == "count") and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "prefix/suffix/contains string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "prefix/suffix/contains part");
    return T_INT
  };
  if (name == "remove_prefix" or name == "remove_suffix") and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "remove prefix/suffix string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "remove prefix/suffix part");
    return T_STR
  };
  if (name == "trim_chars" or name == "trim_start_chars" or name == "trim_end_chars") and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "trim chars string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "trim chars set");
    return T_STR
  };
  if (name == "trim" or name == "trim_start" or name == "trim_end") and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "trim string");
    return T_STR
  };
  if name == "reverse" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "reverse string");
    return T_STR
  };
  if name == "split_at" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "split_at string");
    __need_mask(st, node, vec.get(av, 1), B_INT, "split_at index");
    return __arr(st, T_STR)
  };
  if (name == "is_digit" or name == "is_alpha" or name == "is_alnum" or name == "is_ascii" or name == "is_lower" or name == "is_upper" or name == "is_whitespace") and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "char class string");
    return T_INT
  };
  if name == "byte_at" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "byte_at string");
    __need_mask(st, node, vec.get(av, 1), B_INT, "byte_at index");
    return T_INT
  };
  if name == "char_at" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "char_at string");
    __need_mask(st, node, vec.get(av, 1), B_INT, "char_at index");
    return T_STR
  };
  if (name == "pad_left" or name == "pad_right") and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "pad string");
    __need_mask(st, node, vec.get(av, 1), B_INT, "pad width");
    __need_mask(st, node, vec.get(av, 2), B_STR, "pad fill");
    return T_STR
  };
  if (name == "replace" or name == "replace_first") and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "replace string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "replace old");
    __need_mask(st, node, vec.get(av, 2), B_STR, "replace new");
    return T_STR
  };
  if name == "chars" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "chars string");
    return __arr(st, T_STR)
  };
  if name == "bytes" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "bytes string");
    return __arr(st, T_INT)
  };
  if name == "is_empty" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "is_empty string");
    return T_INT
  };
  if name == "rfind" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "rfind haystack");
    __need_mask(st, node, vec.get(av, 1), B_STR, "rfind needle");
    __need_mask(st, node, vec.get(av, 2), B_INT, "rfind start");
    return T_INT
  };
  if name == "rfind_opt" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "rfind_opt haystack");
    __need_mask(st, node, vec.get(av, 1), B_STR, "rfind_opt needle");
    __need_mask(st, node, vec.get(av, 2), B_INT, "rfind_opt start");
    return __option(st, T_INT)
  };
  if name == "repeat" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "repeat string");
    __need_mask(st, node, vec.get(av, 1), B_INT, "repeat count");
    return T_STR
  };
  if name == "split" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "split string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "split separator");
    return __arr(st, T_STR)
  };
  if (name == "lines" or name == "split_whitespace") and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "string list input");
    return __arr(st, T_STR)
  };
  if name == "split_once" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "split_once string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "split_once separator");
    return __option(st, __arr(st, T_STR))
  };
  if name == "splitn" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "splitn string");
    __need_mask(st, node, vec.get(av, 1), B_STR, "splitn separator");
    __need_mask(st, node, vec.get(av, 2), B_INT, "splitn max");
    return __arr(st, T_STR)
  };
  if (name == "to_upper" or name == "to_lower") and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "case string");
    return T_STR
  };
  if name == "character_code" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "character_code string");
    return T_INT
  };
  if name == "character" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "character code");
    return T_STR
  };
  if name == "from_bytes" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_ARR, "from_bytes array");
    __need_mask(st, node, vec.get(av, 1), B_INT, "from_bytes from");
    __need_mask(st, node, vec.get(av, 2), B_INT, "from_bytes to");
    return T_STR
  };
  if name == "parse_int" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "parse_int string");
    return T_INT
  };
  if name == "parse_float" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "parse_float string");
    return T_FLOAT
  };
  if name == "parse_int_opt" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "parse_int_opt string");
    return __option(st, T_INT)
  };
  if name == "parse_float_opt" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "parse_float_opt string");
    return __option(st, T_FLOAT)
  };
  if name == "to_string" and argc == 1 { return T_STR };
  if name == "slice" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "string slice");
    __need_mask(st, node, vec.get(av, 1), B_INT, "slice from");
    __need_mask(st, node, vec.get(av, 2), B_INT, "slice to");
    return T_STR
  };
  -1
};

let __vec_new_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<int> {
  let t = __var(st);
  let names = ["blocks", "size"];
  let types = [__arr(st, __arr(st, t)), T_INT];
  __rec(st, names, types)
};

let __vec_elem = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let vt<int>)<int> {
  let blocks_t = __rec_field_type(st, vt, "blocks");
  let inner = __elem_type(st, blocks_t);
  __elem_type(st, inner)
};

let __vec_check = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>,  let vt<int>)<int> {
  let k = __kind(st, vt);
  if k == K_VAR or k == K_UNKNOWN or k == K_REC { return 1 };
  if st.strict > 0 {
    __hard(st, node, string.format("type mismatch: vec receiver ({})", [__tk_name(k)]))
  };
  0
};

let __vec_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.vec_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.vec_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  if name == "new" and argc == 0 {
    if array.len(node.type_args) == 1 {
      let et = __ann_type(st, array.at(node.type_args, 0));
      return __rec(st, ["blocks", "size"], [__arr(st, __arr(st, et)), T_INT])
    };
    return __vec_new_type(st)
  };
  if name == "len" and argc == 1 {
    __expr(st, ctx, array.at(node.args, 0));
    return T_INT
  };
  if name == "reserve" and argc == 2 {
    __expr(st, ctx, array.at(node.args, 0));
    let nt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, nt, B_INT, "reserve count");
    return T_NULL
  };
  if name == "to_array" and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    if __vec_check(st, node, vt) == 0 { return T_UNKNOWN };
    return __arr(st, __vec_elem(st, vt))
  };
  if name == "pop" and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    if __vec_check(st, node, vt) == 0 { return T_UNKNOWN };
    return __vec_elem(st, vt)
  };
  if name == "pop_opt" and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    if __vec_check(st, node, vt) == 0 { return __option(st, __var(st)) };
    return __option(st, __vec_elem(st, vt))
  };
  if name == "remove_at" and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, it, B_INT, "vec index");
    if __vec_check(st, node, vt) == 0 { return T_UNKNOWN };
    return __vec_elem(st, vt)
  };
  if (name == "get" or name == "get_opt") and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, it, B_INT, "vec index");
    if __vec_check(st, node, vt) == 0 { return __option(st, __var(st)) };
    if name == "get_opt" { return __option(st, __vec_elem(st, vt)) };
    return __vec_elem(st, vt)
  };
  if name == "get_or" and argc == 3 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let dt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "vec index");
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, dt, "vec default")
      } else {
        __unify(st, node, et, dt, "vec default")
      };
      return et
    };
    return __var(st)
  };
  if (name == "first" or name == "last") and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    if __vec_check(st, node, vt) == 0 { return __var(st) };
    return __vec_elem(st, vt)
  };
  if (name == "first_opt" or name == "last_opt") and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    if __vec_check(st, node, vt) == 0 { return __option(st, __var(st)) };
    return __option(st, __vec_elem(st, vt))
  };
  if name == "is_empty" and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    __vec_check(st, node, vt);
    return T_INT
  };
  if (name == "contains" or name == "index_of" or name == "last_index_of" or name == "count") and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec element")
      } else {
        __unify(st, node, et, xt, "vec element")
      }
    };
    return T_INT
  };
  if name == "resize" and argc == 3 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let nt = __expr(st, ctx, array.at(node.args, 1));
    let xt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, nt, B_INT, "vec resize size");
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec resize element")
      } else {
        __unify(st, node, et, xt, "vec resize element")
      }
    };
    return T_NULL
  };
  if name == "fill" and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec fill element")
      } else {
        __unify(st, node, et, xt, "vec fill element")
      }
    };
    return T_NULL
  };
  if name == "insert_at" and argc == 3 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let xt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "vec index");
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec insert element")
      } else {
        __unify(st, node, et, xt, "vec insert element")
      }
    };
    return T_NULL
  };
  if name == "swap" and argc == 3 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let jt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "vec index");
    __need_mask(st, node, jt, B_INT, "vec index");
    __vec_check(st, node, vt);
    return T_NULL
  };
  if (name == "sum" or name == "product") and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    __vec_check(st, node, vt);
    return __vec_elem(st, vt)
  };
  if (name == "find_opt" or name == "find_last_opt") and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec find element")
      } else {
        __unify(st, node, et, xt, "vec find element")
      }
    };
    return __option(st, __vec_elem(st, vt))
  };
  if (name == "min" or name == "max") and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    __vec_check(st, node, vt);
    return __vec_elem(st, vt)
  };
  if (name == "clone" or name == "unique") and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    __vec_check(st, node, vt);
    return vt
  };
  if name == "concat" and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let ot = __expr(st, ctx, array.at(node.args, 1));
    if __vec_check(st, node, vt) == 1 {
      if __vec_check(st, node, ot) == 1 {
        let et = __vec_elem(st, vt);
        let ek = __kind(st, et);
        if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
          __unify_hard(st, node, et, __vec_elem(st, ot), "vec concat element")
        } else {
          __unify(st, node, et, __vec_elem(st, ot), "vec concat element")
        }
      }
    };
    return vt
  };
  if name == "slice" and argc == 3 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    let tt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, ft, B_INT, "vec slice from");
    __need_mask(st, node, tt, B_INT, "vec slice to");
    __vec_check(st, node, vt);
    return vt
  };
  if name == "sorted" and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    __vec_check(st, node, vt);
    return vt
  };
  if (name == "clear" or name == "reverse" or name == "sort") and argc == 1 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    __vec_check(st, node, vt);
    return T_NULL
  };
  if name == "extend" and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let xs = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, xs, B_ARR, "vec extend array");
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let xk = __kind(st, xs);
      if xk == K_ARR {
        let xe = __elem_type(st, xs);
        let ek = __kind(st, et);
        if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
          __unify_hard(st, node, et, xe, "vec extend element")
        } else {
          __unify(st, node, et, xe, "vec extend element")
        }
      }
    };
    return T_NULL
  };
  if name == "push" and argc == 2 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let xt = __expr(st, ctx, array.at(node.args, 1));
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec element")
      } else {
        __unify(st, node, et, xt, "vec element")
      }
    };
    return T_NULL
  };
  if name == "set" and argc == 3 {
    let vt = __expr(st, ctx, array.at(node.args, 0));
    let it = __expr(st, ctx, array.at(node.args, 1));
    let xt = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, it, B_INT, "vec index");
    if __vec_check(st, node, vt) == 1 {
      let et = __vec_elem(st, vt);
      let ek = __kind(st, et);
      if st.strict > 0 and ek != K_VAR and ek != K_UNKNOWN {
        __unify_hard(st, node, et, xt, "vec element")
      } else {
        __unify(st, node, et, xt, "vec element")
      }
    };
    return T_NULL
  };
  -1
};

let __option_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.option_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.option_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  if name == "none" and argc == 0 {
    let v = __poly_var(st);
    return __option(st, v)
  };
  if name == "some" and argc == 1 {
    let xt = __expr(st, ctx, array.at(node.args, 0));
    return __option(st, xt)
  };
  if (name == "is_some" or name == "is_none") and argc == 1 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    __need_mask(st, node, ot, B_OPTION, string.format("option.{} argument", [name]));
    return T_INT
  };
  if name == "unwrap" and argc == 1 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    __need_mask(st, node, ot, B_OPTION, "option.unwrap argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    if n.kind == K_OPTION { return n.a };
    return __var(st)
  };
  if name == "unwrap_or" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let dt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.unwrap_or argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    if n.kind == K_OPTION {
      if st.strict > 0 {
        __unify_hard(st, node, n.a, dt, "option.unwrap_or default")
      } else {
        __unify(st, node, n.a, dt, "option.unwrap_or default")
      };
      return n.a
    };
    return dt
  };
  if name == "unwrap_or_else" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.unwrap_or_else argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 0 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.unwrap_or_else function arity") }
      };
      if st.strict > 0 {
        __unify_hard(st, node, fnode.a, et, "option.unwrap_or_else function return")
      } else {
        __unify(st, node, fnode.a, et, "option.unwrap_or_else function return")
      };
      return et
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return et
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.unwrap_or_else function ({})", [__tk_name(fk)]))
    };
    return et
  };
  if name == "to_array" and argc == 1 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    __need_mask(st, node, ot, B_OPTION, "option.to_array argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    if n.kind == K_OPTION { return __arr(st, n.a) };
    return __arr(st, __var(st))
  };
  if name == "contains" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let vt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.contains argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    if n.kind == K_OPTION {
      if st.strict > 0 {
        __unify_hard(st, node, n.a, vt, "option.contains value")
      } else {
        __unify(st, node, n.a, vt, "option.contains value")
      }
    };
    return T_INT
  };
  if name == "xor" and argc == 2 {
    let at = __expr(st, ctx, array.at(node.args, 0));
    let bt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, at, B_OPTION, "option.xor first argument");
    __need_mask(st, node, bt, B_OPTION, "option.xor second argument");
    let ar = __resolve(st, at);
    let an = vec.get(st.nodes, ar);
    var ae = T_UNKNOWN;
    if an.kind == K_OPTION { ae = an.a } else { ae = __var(st) };
    let br = __resolve(st, bt);
    let bn = vec.get(st.nodes, br);
    var be = T_UNKNOWN;
    if bn.kind == K_OPTION { be = bn.a } else { be = __var(st) };
    if st.strict > 0 {
      __unify_hard(st, node, ae, be, "option.xor elements")
    } else {
      __unify(st, node, ae, be, "option.xor elements")
    };
    return __option(st, ae)
  };
  if name == "zip" and argc == 3 {
    let at = __expr(st, ctx, array.at(node.args, 0));
    let bt = __expr(st, ctx, array.at(node.args, 1));
    let ft = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, at, B_OPTION, "option.zip first argument");
    __need_mask(st, node, bt, B_OPTION, "option.zip second argument");
    let ar = __resolve(st, at);
    let an = vec.get(st.nodes, ar);
    var ae = T_UNKNOWN;
    if an.kind == K_OPTION { ae = an.a } else { ae = __var(st) };
    let br = __resolve(st, bt);
    let bn = vec.get(st.nodes, br);
    var be = T_UNKNOWN;
    if bn.kind == K_OPTION { be = bn.a } else { be = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 2 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.zip function arity") }
      } else {
        if st.strict > 0 {
          __unify_hard(st, node, array.at(fnode.xs, 0), ae, "option.zip function arg0")
        } else {
          __unify(st, node, array.at(fnode.xs, 0), ae, "option.zip function arg0")
        };
        if st.strict > 0 {
          __unify_hard(st, node, array.at(fnode.xs, 1), be, "option.zip function arg1")
        } else {
          __unify(st, node, array.at(fnode.xs, 1), be, "option.zip function arg1")
        }
      };
      return __option(st, fnode.a)
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return __option(st, __var(st))
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.zip function ({})", [__tk_name(fk)]))
    };
    return __option(st, __var(st))
  };
  if name == "map_or_else" and argc == 3 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let dt = __expr(st, ctx, array.at(node.args, 1));
    let ft = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, ot, B_OPTION, "option.map_or_else argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let dk = __kind(st, dt);
    let fk = __kind(st, ft);
    var has_d = 0;
    var has_f = 0;
    var dnode<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]> = record[ kind: K_UNKNOWN, a: 0, b: 0, xs: [], ys: [], strict: 0, allowed: [], poly: 0 ];
    var fnode<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]> = record[ kind: K_UNKNOWN, a: 0, b: 0, xs: [], ys: [], strict: 0, allowed: [], poly: 0 ];
    if dk == K_FN {
      dnode = vec.get(st.nodes, __resolve(st, dt));
      has_d = 1;
      if array.len(dnode.xs) != 0 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.map_or_else default function arity") }
      }
    } else if dk != K_VAR and dk != K_UNKNOWN {
      if st.strict > 0 {
        __hard(st, node, string.format("type mismatch: option.map_or_else default function ({})", [__tk_name(dk)]))
      }
    };
    if fk == K_FN {
      fnode = vec.get(st.nodes, __resolve(st, ft));
      has_f = 1;
      if array.len(fnode.xs) != 1 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.map_or_else function arity") }
      } else if st.strict > 0 {
        __unify_hard(st, node, array.at(fnode.xs, 0), et, "option.map_or_else function arg")
      } else {
        __unify(st, node, array.at(fnode.xs, 0), et, "option.map_or_else function arg")
      }
    } else if fk != K_VAR and fk != K_UNKNOWN {
      if st.strict > 0 {
        __hard(st, node, string.format("type mismatch: option.map_or_else function ({})", [__tk_name(fk)]))
      }
    };
    if has_d == 1 and has_f == 1 {
      if st.strict > 0 {
        __unify_hard(st, node, fnode.a, dnode.a, "option.map_or_else returns")
      } else {
        __unify(st, node, fnode.a, dnode.a, "option.map_or_else returns")
      };
      return fnode.a
    };
    if has_d == 1 { return dnode.a };
    if has_f == 1 { return fnode.a };
    return __var(st)
  };
  if name == "map_or" and argc == 3 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let dt = __expr(st, ctx, array.at(node.args, 1));
    let ft = __expr(st, ctx, array.at(node.args, 2));
    __need_mask(st, node, ot, B_OPTION, "option.map_or argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 1 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.map_or function arity") }
      } else if st.strict > 0 {
        __unify_hard(st, node, array.at(fnode.xs, 0), et, "option.map_or function arg")
      } else {
        __unify(st, node, array.at(fnode.xs, 0), et, "option.map_or function arg")
      };
      let rk = __kind(st, fnode.a);
      if st.strict > 0 {
        __unify_hard(st, node, fnode.a, dt, "option.map_or default")
      } else {
        __unify(st, node, fnode.a, dt, "option.map_or default")
      };
      return fnode.a
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return dt
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.map_or function ({})", [__tk_name(fk)]))
    };
    return dt
  };
  if name == "map" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.map argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 1 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.map function arity") }
      } else {
        if st.strict > 0 {
          __unify_hard(st, node, array.at(fnode.xs, 0), et, "option.map function arg")
        } else {
          __unify(st, node, array.at(fnode.xs, 0), et, "option.map function arg")
        }
      };
      return __option(st, fnode.a)
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return __option(st, __var(st))
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.map function ({})", [__tk_name(fk)]))
    };
    return __option(st, __var(st))
  };
  if name == "filter" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.filter argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 1 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.filter function arity") }
      } else if st.strict > 0 {
        __unify_hard(st, node, array.at(fnode.xs, 0), et, "option.filter function arg")
      } else {
        __unify(st, node, array.at(fnode.xs, 0), et, "option.filter function arg")
      };
      let rk = __kind(st, fnode.a);
      if st.strict > 0 and rk != K_INT and rk != K_VAR and rk != K_UNKNOWN {
        __hard(st, node, string.format("type mismatch: option.filter predicate ({})", [__tk_name(rk)]))
      };
      return __option(st, et)
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return __option(st, et)
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.filter function ({})", [__tk_name(fk)]))
    };
    return __option(st, et)
  };
  if name == "and_then" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.and_then argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 1 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.and_then function arity") }
      } else if st.strict > 0 {
        __unify_hard(st, node, array.at(fnode.xs, 0), et, "option.and_then function arg")
      } else {
        __unify(st, node, array.at(fnode.xs, 0), et, "option.and_then function arg")
      };
      let rk = __kind(st, fnode.a);
      if rk == K_OPTION { return fnode.a };
      if rk == K_VAR or rk == K_UNKNOWN { return __option(st, __var(st)) };
      if st.strict > 0 {
        __hard(st, node, string.format("type mismatch: option.and_then return ({})", [__tk_name(rk)]))
      };
      return __option(st, __var(st))
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return __option(st, __var(st))
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.and_then function ({})", [__tk_name(fk)]))
    };
    return __option(st, __var(st))
  };
  if name == "or_else" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let ft = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.or_else argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    var et = T_UNKNOWN;
    if n.kind == K_OPTION { et = n.a } else { et = __var(st) };
    let fk = __kind(st, ft);
    if fk == K_FN {
      let fnode = vec.get(st.nodes, __resolve(st, ft));
      if array.len(fnode.xs) != 0 {
        if st.strict > 0 { __hard(st, node, "type mismatch: option.or_else function arity") }
      };
      let rk = __kind(st, fnode.a);
      if rk == K_OPTION {
        let rn = vec.get(st.nodes, __resolve(st, fnode.a));
        if st.strict > 0 {
          __unify_hard(st, node, et, rn.a, "option.or_else element")
        } else {
          __unify(st, node, et, rn.a, "option.or_else element")
        };
        return __option(st, et)
      };
      if rk == K_VAR or rk == K_UNKNOWN { return __option(st, et) };
      if st.strict > 0 {
        __hard(st, node, string.format("type mismatch: option.or_else return ({})", [__tk_name(rk)]))
      };
      return __option(st, et)
    } else if fk == K_VAR or fk == K_UNKNOWN {
      return __option(st, et)
    };
    if st.strict > 0 {
      __hard(st, node, string.format("type mismatch: option.or_else function ({})", [__tk_name(fk)]))
    };
    return __option(st, et)
  };
  if name == "or_with" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let dt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.or argument");
    __need_mask(st, node, dt, B_OPTION, "option.or argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    let dr = __resolve(st, dt);
    let dn = vec.get(st.nodes, dr);
    if n.kind == K_OPTION and dn.kind == K_OPTION {
      if st.strict > 0 {
        __unify_hard(st, node, n.a, dn.a, "option.or element")
      } else {
        __unify(st, node, n.a, dn.a, "option.or element")
      };
      return __option(st, n.a)
    };
    if n.kind == K_OPTION { return __option(st, n.a) };
    return __option(st, __var(st))
  };
  if name == "flatten" and argc == 1 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    __need_mask(st, node, ot, B_OPTION, "option.flatten argument");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    if n.kind == K_OPTION {
      let ir = __resolve(st, n.a);
      let inn = vec.get(st.nodes, ir);
      if inn.kind == K_OPTION { return __option(st, inn.a) };
      if inn.kind == K_VAR or inn.kind == K_UNKNOWN {
        __constrain(st, n.a, B_OPTION, node, "option.flatten element");
        return __option(st, n.a)
      };
      if st.strict > 0 {
        __hard(st, node, string.format("type mismatch: option.flatten element ({})", [__tk_name(inn.kind)]))
      }
    };
    return __option(st, __var(st))
  };
  if name == "expect" and argc == 2 {
    let ot = __expr(st, ctx, array.at(node.args, 0));
    let mt = __expr(st, ctx, array.at(node.args, 1));
    __need_mask(st, node, ot, B_OPTION, "option.expect argument");
    __need_mask(st, node, mt, B_STR, "option.expect message");
    let r = __resolve(st, ot);
    let n = vec.get(st.nodes, r);
    if n.kind == K_OPTION { return n.a };
    return __var(st)
  };
  -1
};

let __mod_args_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<vec<int>> {
  let av<vec<int>> = vec.new();
  var i = 0;
  while i < array.len(node.args) {
    vec.push(av, __expr(st, ctx, array.at(node.args, i)));
    i = i + 1
  };
  av
};

let __io_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.io_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.io_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  let av = __mod_args_type(st, ctx, node);
  if name == "read_fd" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "read_fd fd");
    __need_mask(st, node, vec.get(av, 1), B_INT, "read_fd max");
    return T_STR
  };
  if name == "write_fd" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "write_fd fd");
    __need_mask(st, node, vec.get(av, 1), B_STR, "write_fd string");
    return T_NULL
  };
  if name == "open" and argc == 3 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "open path");
    __need_mask(st, node, vec.get(av, 1), B_INT, "open flags");
    __need_mask(st, node, vec.get(av, 2), B_INT, "open mode");
    return T_INT
  };
  if name == "close" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "close fd");
    return T_NULL
  };
  if name == "isatty" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "isatty fd");
    return T_INT
  };
  if name == "environment" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "environment name");
    return __nullable(st, T_STR)
  };
  if name == "arguments" and argc == 0 { return __arr(st, T_STR) };
  if name == "exit" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "exit code");
    return T_NULL
  };
  if name == "panic" and argc == 1 { return T_NULL };
  if (name == "say" or name == "print") and argc == 1 { return T_NULL };
  if name == "executable_path" and argc == 0 { return T_STR };
  -1
};

let __fs_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.fs_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.fs_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  let av = __mod_args_type(st, ctx, node);
  if name == "file_exists" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "file_exists path");
    return T_INT
  };
  if name == "read_file" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "read_file path");
    return T_STR
  };
  if name == "read_file_opt" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "read_file_opt path");
    return __option(st, T_STR)
  };
  if name == "read_lines" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "read_lines path");
    return __arr(st, T_STR)
  };
  if name == "write_file" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "write_file path");
    __need_mask(st, node, vec.get(av, 1), B_STR, "write_file content");
    return T_NULL
  };
  if name == "write_lines" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "write_lines path");
    __need_mask(st, node, vec.get(av, 1), B_ARR, "write_lines lines");
    return T_NULL
  };
  if name == "append_file" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "append_file path");
    __need_mask(st, node, vec.get(av, 1), B_STR, "append_file content");
    return T_NULL
  };
  if name == "copy_file" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "copy_file src");
    __need_mask(st, node, vec.get(av, 1), B_STR, "copy_file dst");
    return T_NULL
  };
  if name == "remove_file" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "remove_file path");
    return T_INT
  };
  if name == "file_size" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "file_size path");
    return T_INT
  };
  if name == "rename_file" and argc == 2 {
    __need_mask(st, node, vec.get(av, 0), B_STR, "rename_file src");
    __need_mask(st, node, vec.get(av, 1), B_STR, "rename_file dst");
    return T_INT
  };
  -1
};

let __gc_call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  if st.gc_mod_tid < 0 { return -1 };
  let name = __module_call_name(st, ctx, node.callee, st.gc_mod_tid);
  if name == "" { return -1 };
  let argc = array.len(node.args);
  let av = __mod_args_type(st, ctx, node);
  if name == "limit" and argc == 1 {
    __need_mask(st, node, vec.get(av, 0), B_INT, "gc limit");
    return T_NULL
  };
  if (name == "enable" or name == "collect") and argc == 0 {
    if name == "enable" { return T_NULL };
    return T_INT
  };
  if (name == "on" or name == "live" or name == "count") and argc == 0 {
    return T_INT
  };
  -1
};

;; 显式泛型调用实例化：把 fn 参数/返回里的泛型变量替换为本次调用的新鲜变量。
let __subst_type = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let tid<int>,  let from<arr<int>>,  let to<arr<int>>,  let depth<int>)<int> {
  if depth > 30 { return tid };
  let r = __resolve(st, tid);
  var fi = 0;
  while fi < array.len(from) {
    if array.at(from, fi) == r { return array.at(to, fi) };
    fi = fi + 1
  };
  let n = vec.get(st.nodes, r);
  if n.kind == K_ARR { return __arr(st, __subst_type(st, n.a, from, to, depth + 1)) };
  if n.kind == K_OPTION { return __option(st, __subst_type(st, n.a, from, to, depth + 1)) };
  if n.kind == K_NULLABLE { return __nullable(st, __subst_type(st, n.a, from, to, depth + 1)) };
  if n.kind == K_FN {
    let ps<vec<int>> = vec.new();
    var pi = 0;
    while pi < array.len(n.xs) {
      vec.push(ps, __subst_type(st, array.at(n.xs, pi), from, to, depth + 1));
      pi = pi + 1
    };
    let rt = __subst_type(st, n.a, from, to, depth + 1);
    return __fn(st, vec.to_array(ps), rt, n.b)
  };
  if n.kind == K_REC {
    let xs<vec<int>> = vec.new();
    var ri = 0;
    while ri < array.len(n.xs) {
      vec.push(xs, __subst_type(st, array.at(n.xs, ri), from, to, depth + 1));
      ri = ri + 1
    };
    let rrid = __rec(st, n.ys, vec.to_array(xs));
    let rrn = vec.get(st.nodes, rrid);
    rrn.a = n.a;
    return rrid
  };
  if n.kind == K_ENUM {
    let exs<vec<int>> = vec.new();
    var ei = 0;
    while ei < array.len(n.xs) {
      vec.push(exs, __subst_type(st, array.at(n.xs, ei), from, to, depth + 1));
      ei = ei + 1
    };
    return __new_node(st, K_ENUM, 0, 0, vec.to_array(exs), n.ys)
  };
  r
};

let __check_required = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let node<T>, let req_tid<int>, let act_tid<int>, let depth<int>)<null> {
  if depth > 16 { return null };
  let rp = __resolve(st, req_tid);
  let ra = __resolve(st, act_tid);
  if rp == ra { return null };
  let np = vec.get(st.nodes, rp);
  let na = vec.get(st.nodes, ra);
  let rpk = string.format("{}", [rp]);
  if np.kind == K_VAR and map.has(__tvar_traits, rpk) == 1 {
    let req_trs = map.get(__tvar_traits, rpk);
    if na.kind == K_VAR {
      let rak = string.format("{}", [ra]);
      let act_trs = map.get(__tvar_traits, rak);
      var ti = 0;
      while ti < array.len(req_trs) {
        let tr = array.at(req_trs, ti);
        if act_trs is null or __trait_str_in(act_trs, tr) == 0 {
          __hard(st, node, string.format("type mismatch: type parameter does not implement trait '{}'", [tr]))
        };
        ti = ti + 1
      }
    } else if na.kind != K_UNKNOWN {
      let tnm = __type_name(st, ra, 0);
      var ti = 0;
      while ti < array.len(req_trs) {
        let tr = array.at(req_trs, ti);
        let tr_res = __find_trait_impl_d(st, tr, ra, 0);
        if tr_res.ambig == 1 {
          __hard(st, node, string.format("ambiguous trait impl for '{}<{}>'", [tr, tnm]))
        } else if tr_res.ok == 0 {
          __hard(st, node, string.format("type mismatch: type '{}' does not implement trait '{}'", [tnm, tr]))
        };
        ti = ti + 1
      }
    }
  };
  if np.kind == K_VAR and np.strict != 0 {
    let req = np.strict;
    if na.kind == K_VAR {
      if na.strict != 0 {
        if (na.strict & req) != na.strict {
          __hard(st, node, "type mismatch: type argument violates generic bound")
        }
      } else if na.b != 0 and (na.b & req) != na.b {
        __hard(st, node, "type mismatch: type argument violates generic bound")
      }
    } else if na.kind != K_UNKNOWN and __mask_ok(req, na.kind) == 0 {
      __hard(st, node, "type mismatch: type argument violates generic bound")
    };
    return null
  };
  if np.kind == K_FN and na.kind == K_FN {
    __check_required(st, node, np.a, na.a, depth + 1);
    var fpi = 0;
    while fpi < array.len(np.xs) and fpi < array.len(na.xs) {
      __check_required(st, node, array.at(np.xs, fpi), array.at(na.xs, fpi), depth + 1);
      fpi = fpi + 1
    }
  } else if np.kind == K_ENUM and na.kind == K_ENUM {
    var eni = 0;
    while eni < array.len(np.xs) and eni < array.len(na.xs) {
      __check_required(st, node, array.at(np.xs, eni), array.at(na.xs, eni), depth + 1);
      eni = eni + 1
    }
  } else if np.kind == K_ARR and na.kind == K_ARR {
    __check_required(st, node, np.a, na.a, depth + 1)
  } else if np.kind == K_OPTION and na.kind == K_OPTION {
    __check_required(st, node, np.a, na.a, depth + 1)
  } else if np.kind == K_NULLABLE and na.kind == K_NULLABLE {
    __check_required(st, node, np.a, na.a, depth + 1)
  } else if np.kind == K_REC and na.kind == K_REC {
    var ri = 0;
    while ri < array.len(np.ys) {
      let fname = array.at(np.ys, ri);
      var ai = 0;
      while ai < array.len(na.ys) {
        if array.at(na.ys, ai) == fname {
          __check_required(st, node, array.at(np.xs, ri), array.at(na.xs, ai), depth + 1);
          ai = array.len(na.ys)
        } else {
          ai = ai + 1
        }
      };
      ri = ri + 1
    }
  };
  null
};

let __record_gv = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let val_node<Node>, let expected_tid<int>, let actual_tid<int>)<null> {
  let av = __resolve(st, expected_tid);
  let an = vec.get(st.nodes, av);
  let vtr = __resolve(st, actual_tid);
  let vtn = vec.get(st.nodes, vtr);
  let gv_key = string.format("{}", [vtr]);
  if an.kind == K_FN and vtn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
    let gv_old = map.get(__fn_generics, gv_key);
    let gv_newv<vec<int>> = vec.new();
    var gvi = 0;
    while gvi < array.len(gv_old) {
      let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
      let gvnv = __var(st);
      let gvnvn = vec.get(st.nodes, gvnv);
      gvnvn.b = gvo.b;
      gvnvn.strict = gvo.strict;
      vec.push(gv_newv, gvnv);
      gvi = gvi + 1
    };
    let gv_newids = vec.to_array(gv_newv);
    let gv_subp<vec<int>> = vec.new();
    gvi = 0;
    while gvi < array.len(vtn.xs) {
      vec.push(gv_subp, __subst_type(st, array.at(vtn.xs, gvi), gv_old, gv_newids, 0));
      gvi = gvi + 1
    };
    let gv_subr = __subst_type(st, vtn.a, gv_old, gv_newids, 0);
    let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
    __unify_hard(st, val_node, gv_inst, expected_tid, "generic function value");
    if map.has(st.fn_pos, gv_key) == 1 {
      let gv_fp_v = map.get(st.fn_pos, gv_key);
      if gv_fp_v is not null {
        let gv_fp = gv_fp_v;
        var gv_caller = "";
        if vec.len(__cur_gen_stack) > 0 {
          gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
        };
        vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                   args: [],
                                   mod: st.mod_name,
                                   line: val_node.line,
                                   col: val_node.col,
                                   gids: gv_newids,
                                   caller: gv_caller ])
      }
    }
  };
  null
};

let __prop_lit_gv = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let val_node<Node>, let expected_tid<int>, let actual_tid<int>)<null> {
  if val_node.k == ast.K_RECORD {
    let atr = __resolve(st, expected_tid);
    let atn = vec.get(st.nodes, atr);
    let vtr = __resolve(st, actual_tid);
    let vtn = vec.get(st.nodes, vtr);
    if atn.kind == K_REC and vtn.kind == K_REC {
      if array.len(vtn.ys) > array.len(atn.ys) {
        var extra_nm = array.at(vtn.ys, array.len(atn.ys));
        var ei = 0;
        while ei < array.len(vtn.ys) {
          let fnm = array.at(vtn.ys, ei);
          var found = 0;
          var ej = 0;
          while ej < array.len(atn.ys) {
            if array.at(atn.ys, ej) == fnm { found = 1; break };
            ej = ej + 1
          };
          if found == 0 { extra_nm = fnm; break };
          ei = ei + 1
        };
        __hard(st, val_node, string.format("type mismatch: record literal has extra field '{}' not in expected record", [extra_nm]))
      } else if array.len(vtn.ys) < array.len(atn.ys) {
        var miss_nm = array.at(atn.ys, array.len(vtn.ys));
        var mi = 0;
        while mi < array.len(atn.ys) {
          let mnm = array.at(atn.ys, mi);
          var found2 = 0;
          var mj = 0;
          while mj < array.len(vtn.ys) {
            if array.at(vtn.ys, mj) == mnm { found2 = 1; break };
            mj = mj + 1
          };
          if found2 == 0 { miss_nm = mnm; break };
          mi = mi + 1
        };
        __hard(st, val_node, string.format("type mismatch: record literal is missing field '{}' required by expected record", [miss_nm]))
      };
      var sfi = 0;
      while sfi < array.len(val_node.fields) {
        let fld = array.at(val_node.fields, sfi);
        let fv = fld.value;
        if fv.k == ast.K_SYM or fv.k == ast.K_FIELD {
          var ex_i = -1;
          var ex_j = 0;
          while ex_j < array.len(atn.ys) and ex_i < 0 {
            if array.at(atn.ys, ex_j) == fld.name { ex_i = ex_j };
            ex_j = ex_j + 1
          };
          var ac_i = -1;
          var ac_j = 0;
          while ac_j < array.len(vtn.ys) and ac_i < 0 {
            if array.at(vtn.ys, ac_j) == fld.name { ac_i = ac_j };
            ac_j = ac_j + 1
          };
          if ex_i >= 0 and ac_i >= 0 {
            __record_gv(st, fv, array.at(atn.xs, ex_i), array.at(vtn.xs, ac_i))
          }
        };
        sfi = sfi + 1
      }
    }
  } else if val_node.k == ast.K_ARRAY {
    let atr = __resolve(st, expected_tid);
    let atn = vec.get(st.nodes, atr);
    let vtr = __resolve(st, actual_tid);
    let vtn = vec.get(st.nodes, vtr);
    if atn.kind == K_ARR and vtn.kind == K_ARR {
      var sei = 0;
      while sei < array.len(val_node.elements) {
        let el = array.at(val_node.elements, sei);
        if el.k == ast.K_SYM or el.k == ast.K_FIELD {
          __record_gv(st, el, atn.a, vtn.a)
        } else if el.k == ast.K_RECORD or el.k == ast.K_ARRAY {
          __prop_lit_gv(st, el, atn.a, vtn.a)
        };
        sei = sei + 1
      }
    }
  } else if val_node.k == ast.K_SYM or val_node.k == ast.K_FIELD {
    __record_gv(st, val_node, expected_tid, actual_tid)
  };
  null
};

let __call = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<int> {
  let cal0 = node.callee;
  if cal0.k == ast.K_FIELD and cal0.recv.k == ast.K_SYM {
    let sres = __string_call(st, ctx, node);
    if sres >= 0 { return sres };
    let ares = __array_call(st, ctx, node);
    if ares >= 0 { return ares };
    let mres = __map_call(st, ctx, node);
    if mres >= 0 { return mres };
    let ires = __io_call(st, ctx, node);
    if ires >= 0 { return ires };
    let rres = __record_call(st, ctx, node);
    if rres >= 0 { return rres };
    let vres = __vec_call(st, ctx, node);
    if vres >= 0 { return vres };
    let ores = __option_call(st, ctx, node);
    if ores >= 0 { return ores };
    let tres = __type_call(st, ctx, node);
    if tres >= 0 { return tres };
    let fres = __fs_call(st, ctx, node);
    if fres >= 0 { return fres };
    let gres = __gc_call(st, ctx, node);
    if gres >= 0 { return gres };
    ;; 显式 Trait 调用：Show<Point>.show(p) 或 固有方法关联调用：Point.new(...)
    let cal_r = cal0.recv;
    if cal_r.k == ast.K_SYM {
      if array.len(node.type_args) == 0 and map.has(__galias_cache, cal_r.name) == 1 {
        let ga = map.get(__galias_cache, cal_r.name);
        if array.len(ga.params) == 0 {
          let assoc_t = __ann_type(st, ga.body);
          let inh_res = __find_trait_impl_d(st, "__inherent", assoc_t, 0);
          if inh_res.ok == 1 and map.has(inh_res.imp, cal0.name) == 1 {
            let fn_tv = map.get(inh_res.imp, cal0.name);
            let fn_tid<int> = fn_tv;
            let fn_node = vec.get(st.nodes, __resolve(st, fn_tid));
            var ai = 0;
            while ai < array.len(node.args) {
              let at = __expr(st, ctx, array.at(node.args, ai));
              if ai < array.len(fn_node.xs) {
                __unify(st, array.at(node.args, ai), array.at(fn_node.xs, ai), at, "associated method arg")
              };
              ai = ai + 1
            };
            if array.len(node.args) != array.len(fn_node.xs) {
              __hard(st, node, string.format("type mismatch: method '{}.{}' expects {} args, got {}",
                                             [cal_r.name, cal0.name, array.len(fn_node.xs), array.len(node.args)]))
            };
            let td_row<arr<str>> = ["__inherent", inh_res.key_suffix, cal0.name, "assoc"];
            map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row]);
            return fn_node.a
          }
        }
      };
      if array.len(node.type_args) == 1 and map.has(__trait_decls, cal_r.name) == 1 {
        let tr_name = cal_r.name;
        let target_t = __ann_type(st, array.at(node.type_args, 0));
        let tnm = __type_name(st, target_t, 0);
        let tr_res = __find_trait_impl_d(st, tr_name, target_t, 0);
        if tr_res.ambig == 1 {
          __hard(st, node, string.format("ambiguous trait impl for '{}<{}>'", [tr_name, tnm]));
          return T_UNKNOWN
        };
        if tr_res.ok == 0 {
          __hard(st, node, string.format("type mismatch: type '{}' does not implement trait '{}'", [tnm, tr_name]));
          return T_UNKNOWN
        };
        let imp = tr_res.imp;
        let fn_tv = map.get(imp, cal0.name);
        if fn_tv == null {
          __hard(st, node, string.format("type mismatch: trait '{}' has no method '{}'", [tr_name, cal0.name]));
          return T_UNKNOWN
        };
        let fn_tid<int> = fn_tv;
        let fn_node = vec.get(st.nodes, __resolve(st, fn_tid));
        var ai = 0;
        while ai < array.len(node.args) {
          let at = __expr(st, ctx, array.at(node.args, ai));
          if ai < array.len(fn_node.xs) {
            __unify(st, array.at(node.args, ai), array.at(fn_node.xs, ai), at, "trait call argument")
          };
          ai = ai + 1
        };
        if array.len(node.args) != array.len(fn_node.xs) {
          __hard(st, node, string.format("type mismatch: trait method '{}' expects {} args, got {}",
                                         [cal0.name, array.len(fn_node.xs), array.len(node.args)]))
        };
        let td_row<arr<str>> = [tr_name, tnm, cal0.name, "explicit"];
        map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row]);
        return fn_node.a
      }
    }
  };
  ;; 点号 Trait 方法调用：x.show(args)（具体类型或泛型 T: Show）
  if cal0.k == ast.K_FIELD and array.len(node.type_args) == 0 and map.has(__trait_method_index, cal0.name) == 1 {
    var is_mod_sym = 0;
    let rsym = cal0.recv;
    if rsym.k == ast.K_SYM {
      let rtid0 = __lookup(ctx, rsym.name);
      if rtid0 >= 0 {
        let rn0 = vec.get(st.nodes, __resolve(st, rtid0));
        if rn0.kind == K_REC and __trait_str_in(rn0.ys, cal0.name) == 1 { is_mod_sym = 1 }
      }
    };
    if is_mod_sym == 0 {
      let recv_t = __resolve(st, __expr(st, ctx, cal0.recv));
      let rn = vec.get(st.nodes, recv_t);
      var has_own_field = 0;
      if rn.kind == K_REC and __trait_str_in(rn.ys, cal0.name) == 1 { has_own_field = 1 };
      if has_own_field == 0 {
        let rtk = string.format("{}", [recv_t]);
        if rn.kind == K_VAR and map.has(__tvar_traits, rtk) == 1 {
          let trs = map.get(__tvar_traits, rtk);
          var ti = 0;
          while ti < array.len(trs) {
            let tr = array.at(trs, ti);
            let tms = map.get(__trait_decls, tr);
            if tms is not null {
              var mi = 0;
              while mi < array.len(tms) {
                let tm = array.at(tms, mi);
                if tm.name == cal0.name {
                  let self_map<map<str,int>> = map.new();
                  map.put(self_map, "Self", recv_t);
                  vec.push(__tparam_active, self_map);
                  let mfn_t = __ann_type(st, tm.type);
                  vec.pop(__tparam_active);
                  let mfn = vec.get(st.nodes, __resolve(st, mfn_t));
                  var ai = 0;
                  while ai < array.len(node.args) {
                    let at = __expr(st, ctx, array.at(node.args, ai));
                    if ai + 1 < array.len(mfn.xs) {
                      __unify(st, array.at(node.args, ai), array.at(mfn.xs, ai + 1), at, "trait method arg")
                    };
                    ai = ai + 1
                  };
                  if array.len(node.args) + 1 != array.len(mfn.xs) {
                    __hard(st, node, string.format("type mismatch: trait method '{}' expects {} args, got {}",
                                                   [cal0.name, array.len(mfn.xs) - 1, array.len(node.args)]))
                  };
                  var gnm = "";
                  if array.len(rn.ys) > 0 { gnm = array.at(rn.ys, 0) };
                  let td_row<arr<str>> = [tr, gnm, cal0.name, "dot"];
                  map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row]);
                  return mfn.a
                };
                mi = mi + 1
              }
            };
            ti = ti + 1
          }
        } else if rn.kind != K_VAR and rn.kind != K_UNKNOWN {
          let tnm = __type_name(st, recv_t, 0);
          let inh_res = __find_trait_impl_d(st, "__inherent", recv_t, 0);
          if inh_res.ok == 1 and map.has(inh_res.imp, cal0.name) == 1 {
            let fn_tv = map.get(inh_res.imp, cal0.name);
            let fn_tid<int> = fn_tv;
            let fn_node = vec.get(st.nodes, __resolve(st, fn_tid));
            var ai = 0;
            while ai < array.len(node.args) {
              let at = __expr(st, ctx, array.at(node.args, ai));
              if ai + 1 < array.len(fn_node.xs) {
                __unify(st, array.at(node.args, ai), array.at(fn_node.xs, ai + 1), at, "method arg")
              };
              ai = ai + 1
            };
            if array.len(node.args) + 1 != array.len(fn_node.xs) {
              __hard(st, node, string.format("type mismatch: method '{}' expects {} args, got {}",
                                             [cal0.name, array.len(fn_node.xs) - 1, array.len(node.args)]))
            };
            let inh_ks = inh_res.key_suffix;
            if array.len(inh_ks) >= 3 and string.slice(inh_ks, 0, 3) == "@g:" {
              let td_row<arr<str>> = ["__inherent", tnm, cal0.name, "dot", inh_ks];
              map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row])
            } else {
              let td_row<arr<str>> = ["__inherent", inh_ks, cal0.name, "dot"];
              map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row])
            };
            return fn_node.a
          };
          let cand_trs = map.get(__trait_method_index, cal0.name);
          var ci = 0;
          while ci < array.len(cand_trs) {
            let tr = array.at(cand_trs, ci);
            let tr_res = __find_trait_impl_d(st, tr, recv_t, 0);
            if tr_res.ambig == 1 {
              __hard(st, node, string.format("ambiguous trait impl for '{}<{}>'", [tr, tnm]));
              return T_UNKNOWN
            };
            if tr_res.ok == 1 {
              let imp = tr_res.imp;
              let fn_tv = map.get(imp, cal0.name);
              if fn_tv != null {
                let fn_tid<int> = fn_tv;
                let fn_node = vec.get(st.nodes, __resolve(st, fn_tid));
                var ai = 0;
                while ai < array.len(node.args) {
                  let at = __expr(st, ctx, array.at(node.args, ai));
                  if ai + 1 < array.len(fn_node.xs) {
                    __unify(st, array.at(node.args, ai), array.at(fn_node.xs, ai + 1), at, "trait method arg")
                  };
                  ai = ai + 1
                };
                if array.len(node.args) + 1 != array.len(fn_node.xs) {
                  __hard(st, node, string.format("type mismatch: trait method '{}' expects {} args, got {}",
                                                 [cal0.name, array.len(fn_node.xs) - 1, array.len(node.args)]))
                };
                let tr_ks = tr_res.key_suffix;
                if array.len(tr_ks) >= 3 and string.slice(tr_ks, 0, 3) == "@g:" {
                  let td_row<arr<str>> = [tr, tnm, cal0.name, "dot", tr_ks];
                  map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row])
                } else {
                  let td_row<arr<str>> = [tr, tr_ks, cal0.name, "dot"];
                  map.put(st.auto_types, string.format("td:{}:{}:{}", [st.mod_name, node.line, node.col]), [td_row])
                };
                return fn_node.a
              }
            };
            ci = ci + 1
          }
        }
      }
    }
  };
  st.stats.calls = st.stats.calls + 1;
  var callee = __expr(st, ctx, node.callee);
  let args<vec<int>> = vec.new();
  var i = 0;
  while i < array.len(node.args) {
    vec.push(args, __expr(st, ctx, array.at(node.args, i)));
    i = i + 1
  };
  ;; 自动提升纯步骤：flow.step(wf, name, f) / flow.step_if(wf, cond, name, f)
  ;; 当 f 是 fn(Ctx) -> Ctx（或带 __call: fn(Ctx) -> Ctx 的纯工作流）而 wf 返回 Result<Ctx, E> 时，
  ;; 自动重写为 flow.map_step / flow.map_step_if，省去手动写 result.ok。
  let cf = node.callee;
  if cf.k == ast.K_FIELD {
    var fl_idx = -1;
    var fl_alt = "";
    if cf.name == "step" and vec.len(args) == 3 { fl_idx = 2; fl_alt = "map_step" }
    else if cf.name == "step_if" and vec.len(args) == 4 { fl_idx = 3; fl_alt = "map_step_if" };
    if fl_idx >= 0 {
      let wf_rt = __resolve(st, vec.get(args, 0));
      let wf_cf = __rec_call_fn(st, wf_rt);
      if wf_cf >= 0 {
        let wf_cfn = vec.get(st.nodes, wf_cf);
        if wf_cfn.kind == K_FN and array.len(wf_cfn.xs) == 1 {
          let ctx_t = array.at(wf_cfn.xs, 0);
          let ret_r = __resolve(st, wf_cfn.a);
          let ret_n = vec.get(st.nodes, ret_r);
          var is_res_wf = 0;
          if ret_n.kind == K_ENUM and array.len(ret_n.ys) == 2 {
            if array.at(ret_n.ys, 0) == "Ok" and array.at(ret_n.ys, 1) == "Err" {
              is_res_wf = 1
            }
          };
          if is_res_wf == 1 {
            let arg_ft = __resolve(st, vec.get(args, fl_idx));
            var eff_ft = arg_ft;
            if __kind(st, eff_ft) == K_REC {
              let rec_cf = __rec_call_fn(st, eff_ft);
              if rec_cf >= 0 { eff_ft = rec_cf }
            };
            let eff_fn = vec.get(st.nodes, eff_ft);
            if eff_fn.kind == K_FN and array.len(eff_fn.xs) == 1 {
              let fre_r = __resolve(st, eff_fn.a);
              let fre_n = vec.get(st.nodes, fre_r);
              var is_res_f = 0;
              if fre_n.kind == K_ENUM and array.len(fre_n.ys) == 2 {
                if array.at(fre_n.ys, 0) == "Ok" and array.at(fre_n.ys, 1) == "Err" {
                  is_res_f = 1
                }
              };
              if is_res_f == 0 and __compat(st, eff_fn.a, ctx_t, 0) == 1 {
                let recv_t = __resolve(st, __expr(st, ctx, cf.recv));
                let recv_n = vec.get(st.nodes, recv_t);
                if recv_n.kind == K_REC {
                  var msi = 0;
                  var has_ms = 0;
                  while msi < array.len(recv_n.ys) {
                    if array.at(recv_n.ys, msi) == fl_alt { has_ms = 1 };
                    msi = msi + 1
                  };
                  if has_ms == 1 {
                    cf.name = fl_alt;
                    callee = __expr(st, ctx, node.callee)
                  }
                }
              }
            }
          }
        }
      }
    }
  };
  var r = __resolve(st, callee);
  var n = vec.get(st.nodes, r);
  var kind = n.kind;
  if kind == K_REC {
    let cfn = __rec_call_fn(st, r);
    if cfn >= 0 {
      map.put(st.auto_types, string.format("fc:{}:{}:{}:{}", [st.mod_name, node.callee.k, node.callee.line, node.callee.col]), [["1"]]);
      r = cfn;
      n = vec.get(st.nodes, r);
      kind = n.kind
    }
  };
  if kind == K_UNKNOWN { return T_UNKNOWN };
  if kind == K_VAR {
    __constrain(st, r, B_FN, node, "call target");
    return T_UNKNOWN
  };
  if kind != K_FN {
    if st.strict > 0 {
      __hard(st, node, "type mismatch: call target is not a function")
    };
    __bump_mismatch(st);
    return T_UNKNOWN
  };
  var ps = n.xs;
  var ret_t = n.a;
  let rest = n.b;
  let gk = string.format("{}", [r]);
  var is_flow_call = 0;
  var real_targs<arr<NodeType>> = node.type_args;
  if array.len(node.type_args) == 1 and array.at(node.type_args, 0).name == "__nb_flow_call__" {
    is_flow_call = 1;
    real_targs = []
  };
  if array.len(n.ys) == 1 and array.at(n.ys, 0) == "__nb_step__" and is_flow_call == 0 {
    __hard(st, node, "'step' cannot be called directly outside a 'flow' block")
  };
  let ta_count = array.len(real_targs);
  var call_gids<arr<int>> = [];
  if ta_count > 0 {
    if map.has(__fn_generics, gk) == 0 {
      if st.strict > 0 {
        __hard(st, node, "type mismatch: explicit type arguments on non-generic function")
      }
    } else {
      let old_ids = map.get(__fn_generics, gk);
      if ta_count != array.len(old_ids) {
        if st.strict > 0 {
          __hard(st, node, string.format("type mismatch: generic type argument arity {} != {}",
                                         [ta_count, array.len(old_ids)]))
        }
      } else {
        let newv<vec<int>> = vec.new();
        var gi = 0;
        while gi < ta_count {
          let oldn = vec.get(st.nodes, __resolve(st, array.at(old_ids, gi)));
          let ta_node = array.at(real_targs, gi);
          __check_known_type_arg(st, node, ta_node);
          let tid = __ann_type(st, ta_node);
          if oldn.b != 0 and __mask_ok(oldn.b, __kind(st, tid)) == 0 {
            __hard(st, node, string.format("type mismatch: type argument {} violates generic bound",
                                           [gi]))
          };
          vec.push(newv, tid);
          gi = gi + 1
        };
        let new_ids = vec.to_array(newv);
        call_gids = new_ids;
        var bgi = 0;
        while bgi < array.len(old_ids) and bgi < array.len(new_ids) {
          __check_required(st, node, array.at(old_ids, bgi), array.at(new_ids, bgi), 0);
          bgi = bgi + 1
        };
        var tn_ok = 1;
        let tparts<vec<str>> = vec.new();
        var tni = 0;
        while tni < array.len(new_ids) {
          let tnm = __type_name(st, array.at(new_ids, tni), 0);
          if tnm == "" { tn_ok = 0 } else { vec.push(tparts, tnm) };
          tni = tni + 1
        };
        if tn_ok == 1 and vec.len(tparts) > 0 {
          let trows<vec<arr<str>>> = vec.new();
          var tri = 0;
          while tri < vec.len(tparts) {
            let one<arr<str>> = [vec.get(tparts, tri)];
            vec.push(trows, one);
            tri = tri + 1
          };
          map.put(st.auto_types, string.format("t:{}:{}:{}", [st.mod_name, node.line, node.col]), vec.to_array(trows));
          if map.has(st.fn_pos, gk) == 1 {
            let fpv = map.get(st.fn_pos, gk);
            if fpv is not null {
              let fpr = fpv;
              map.put(st.auto_types, string.format("tg:{}:{}:{}:{}", [fpr.key, st.mod_name, node.line, node.col]), vec.to_array(trows))
            }
          }
        };
        let psv<vec<int>> = vec.new();
        gi = 0;
        while gi < array.len(ps) {
          vec.push(psv, __subst_type(st, array.at(ps, gi), old_ids, new_ids, 0));
          gi = gi + 1
        };
        ps = vec.to_array(psv);
        ret_t = __subst_type(st, n.a, old_ids, new_ids, 0)
      }
    }
  } else if map.has(__fn_generics, gk) == 1 {
    let old_ids = map.get(__fn_generics, gk);
    let newv<vec<int>> = vec.new();
    var gi = 0;
    while gi < array.len(old_ids) {
      let old_gid = __resolve(st, array.at(old_ids, gi));
      let oldn = vec.get(st.nodes, old_gid);
      let nv = __var(st);
      let nvn = vec.get(st.nodes, nv);
      nvn.b = oldn.b;
      nvn.strict = oldn.strict;
      let ogk = string.format("{}", [old_gid]);
      if map.has(__tvar_traits, ogk) == 1 {
        map.put(__tvar_traits, string.format("{}", [nv]), map.get(__tvar_traits, ogk))
      };
      vec.push(newv, nv);
      gi = gi + 1
    };
    let new_ids = vec.to_array(newv);
    call_gids = new_ids;
    let psv<vec<int>> = vec.new();
    gi = 0;
    while gi < array.len(ps) {
      vec.push(psv, __subst_type(st, array.at(ps, gi), old_ids, new_ids, 0));
      gi = gi + 1
    };
    ps = vec.to_array(psv);
    ret_t = __subst_type(st, n.a, old_ids, new_ids, 0);
    var bci = 0;
    while bci < array.len(ps) and bci < vec.len(args) {
      let coerced_a = __coerce_to_fn(st, array.at(node.args, bci), array.at(ps, bci), vec.get(args, bci));
      if coerced_a != vec.get(args, bci) { vec.set(args, bci, coerced_a) };
      __check_required(st, node, array.at(ps, bci), vec.get(args, bci), 0);
      bci = bci + 1
    }
  };
  var fci = 0;
  while fci < array.len(ps) and fci < vec.len(args) {
    let coerced_a = __coerce_to_fn(st, array.at(node.args, fci), array.at(ps, fci), vec.get(args, fci));
    if coerced_a != vec.get(args, fci) { vec.set(args, fci, coerced_a) };
    fci = fci + 1
  };
  ;; 泛型函数作为值传递：若实参是泛型函数符号、形参是具体函数类型，
  ;; 按函数类型实例化泛型类型参数并记录值位置的特化请求。
  var gv_i = 0;
  while gv_i < array.len(node.args) and gv_i < array.len(ps) {
    let gv_node = array.at(node.args, gv_i);
    if gv_node.k == ast.K_SYM or gv_node.k == ast.K_FIELD {
      let gv_tid = __resolve(st, vec.get(args, gv_i));
      let gv_tn = vec.get(st.nodes, gv_tid);
      let gv_key = string.format("{}", [gv_tid]);
      let gv_pt = __resolve(st, array.at(ps, gv_i));
      let gv_pn = vec.get(st.nodes, gv_pt);
      if gv_tn.kind == K_FN and gv_pn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
        let gv_old = map.get(__fn_generics, gv_key);
        let gv_newv<vec<int>> = vec.new();
        var gvi = 0;
        while gvi < array.len(gv_old) {
          let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
          let gvnv = __var(st);
          let gvnvn = vec.get(st.nodes, gvnv);
          gvnvn.b = gvo.b;
          gvnvn.strict = gvo.strict;
          vec.push(gv_newv, gvnv);
          gvi = gvi + 1
        };
        let gv_newids = vec.to_array(gv_newv);
        let gv_subp<vec<int>> = vec.new();
        gvi = 0;
        while gvi < array.len(gv_tn.xs) {
          vec.push(gv_subp, __subst_type(st, array.at(gv_tn.xs, gvi), gv_old, gv_newids, 0));
          gvi = gvi + 1
        };
        let gv_subr = __subst_type(st, gv_tn.a, gv_old, gv_newids, 0);
        let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
        __unify_hard(st, gv_node, gv_inst, gv_pt, "generic function value");
        vec.set(args, gv_i, gv_inst);
        if map.has(st.fn_pos, gv_key) == 1 {
          let gv_fp_v = map.get(st.fn_pos, gv_key);
          if gv_fp_v is not null {
            let gv_fp = gv_fp_v;
            var gv_caller = "";
            if vec.len(__cur_gen_stack) > 0 {
              gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
            };
            vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                       args: [],
                                       mod: st.mod_name,
                                       line: gv_node.line,
                                       col: gv_node.col,
                                       gids: gv_newids,
                                       caller: gv_caller ])
          }
        }
      }
    };
    gv_i = gv_i + 1
  };
  var gl_i = 0;
  while gl_i < array.len(node.args) and gl_i < array.len(ps) {
    let gl_node = array.at(node.args, gl_i);
    if gl_node.k == ast.K_RECORD or gl_node.k == ast.K_ARRAY {
      __prop_lit_gv(st, gl_node, array.at(ps, gl_i), vec.get(args, gl_i))
    };
    gl_i = gl_i + 1
  };
  var auto_cand = 0;
  if map.has(st.fn_pos, string.format("{}", [r])) == 1 {
    let fp = map.get(st.fn_pos, string.format("{}", [r]));
    auto_cand = 1;
    var caller_key = "";
    if vec.len(__cur_gen_stack) > 0 {
      caller_key = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
    };
    vec.push(st.calls, record[ key: fp.key, n: fp.n,
                               args: vec.to_array(args),
                               mod: st.mod_name, line: node.line, col: node.col,
                               gids: call_gids, caller: caller_key ])
  };
  if rest == 0 {
    if array.len(ps) != array.len(node.args) {
      if st.strict > 0 {
        __hard(st, node, string.format("type mismatch: call arity {} != {}",
                                      [array.len(node.args), array.len(ps)]))
      };
      __bump_mismatch(st);
      return ret_t
    };
    i = 0;
    while i < array.len(ps) {
      let pid = array.at(ps, i);
      var al<arr<int>> = [];
      if i < array.len(n.allowed) {
        al = array.at(n.allowed, i)
      };
      if n.strict == 1 and array.len(al) > 0 {
        let ak = __kind(st, vec.get(args, i));
        var ok = 0;
        if ak == K_UNKNOWN or ak == K_VAR { ok = 1 } else {
          var aj = 0;
          while aj < array.len(al) {
            if __kind(st, array.at(al, aj)) == ak { ok = 1 };
            aj = aj + 1
          }
        };
        if ok == 0 {
          __hard(st, node, string.format("type mismatch: arg {} ({})", [i, __tk_name(ak)]))
        }
      } else if n.strict == 1 {
        __unify_hard(st, node, pid, vec.get(args, i),
                     string.format("arg {}", [i]))
      } else {
        let pk = __kind(st, pid);
        let ak = __kind(st, vec.get(args, i));
        var scalar_mix = 0;
        if auto_cand == 1 and pk != ak and
           (pk == K_INT or pk == K_FLOAT or pk == K_STR) and
           (ak == K_INT or ak == K_FLOAT or ak == K_STR) {
          scalar_mix = 1
        };
        if scalar_mix == 0 {
          __unify(st, node, pid, vec.get(args, i),
                  string.format("arg {}", [i]))
        }
      };
      i = i + 1
    }
  } else {
    ;; rest：参数类型按位置对齐前 n 个，剩余忽略；返回照常。
    var lim = array.len(ps);
    if array.len(node.args) < lim { lim = array.len(node.args) };
    i = 0;
    while i < lim {
      __unify(st, node, array.at(ps, i), vec.get(args, i),
              string.format("arg {}", [i]));
      i = i + 1
    }
  };
  ret_t
};

let __lambda = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, params:arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>, body:record[k:int, line:int, col:int, body:arr<Node>], has_lmb:int, ret_types:arr<NodeType>?, generics:arr<str>, generic_bounds:arr<arr<NodeType>>]>)<int> {
  st.stats.lams = st.stats.lams + 1;
  let key = __pos_key(node);
  var fn = map.get(st.sigs, key);
  if fn == null {
    fn = __make_sig(st, node)
  } else {
    map.remove(st.sigs, key)
  };
  var tp_pushed = 0;
  if array.len(node.generics) > 0 {
    let tk = string.format("{}:{}:{}", [st.mod_name, node.line, node.col]);
    let tm = map.get(__tparam_cache, tk);
    if tm is not null {
      vec.push(__tparam_active, tm);
      tp_pushed = 1
    }
  };
  let n = vec.get(st.nodes, __resolve(st, fn));
  let params = n.xs;
  let old_ret = ctx.ret;
  ctx.ret = n.a;
  __push_scope(ctx);
  var i = 0;
  while i < array.len(node.params) {
    let p = array.at(node.params, i);
    let pt = array.at(params, i);
    __declare(ctx, p.name, pt);
    let pts_v = p.types;
    if pts_v is not null {
      let pts = pts_v;
      if array.len(pts) == 1 {
        let at = __ann_type(st, array.at(pts, 0));
        __unify_hard(st, p, pt, at, string.format("parameter '{}'", [p.name]))
      }
    } else if i == 0 and p.name == "self" and __impl_self_tid >= 0 {
      __unify_hard(st, p, pt, __impl_self_tid, "parameter 'self'");
      __impl_self_tid = -1
    };
    i = i + 1
  };
  var lam_ann = 0;
  var lam_generic = 0;
  var ai = 0;
  while ai < array.len(node.params) {
    let pp = array.at(node.params, ai);
    let pts_v = pp.types;
    if pts_v is not null {
      lam_ann = 1;
      let pts = pts_v;
      if array.len(pts) > 1 { lam_generic = 1 }
    };
    ai = ai + 1
  };
  let lrts_v = node.ret_types;
  if lrts_v is not null {
    lam_ann = 1;
    let lrts = lrts_v;
    if array.len(lrts) > 1 { lam_generic = 1 }
  };
  if node.has_lmb >= 2 {
    n.ys = ["__nb_step__"]
  };
  if lam_ann == 1 { st.strict = st.strict + 1 };
  var gen_frame_pushed = 0;
  if array.len(node.generics) > 0 {
    let gfkey = string.format("g:{}:{}:{}", [st.mod_name, node.line, node.col]);
    map.put(__gen_names, gfkey, node.generics);
    vec.push(__cur_gen_stack, gfkey);
    gen_frame_pushed = 1
  };
  let body_t = __block_inner(st, ctx, node.body);
  if gen_frame_pushed == 1 { vec.pop(__cur_gen_stack) };
  if lam_ann == 1 { st.strict = st.strict - 1 };
  __pop_scope(ctx);
  let lrts_v2 = node.ret_types;
  if lrts_v2 is not null {
    let lrts = lrts_v2;
    if array.len(lrts) == 1 {
      let rt = __ann_type(st, array.at(lrts, 0));
      let bbody = node.body.body;
      if array.len(bbody) > 0 {
        var tailn = array.at(bbody, array.len(bbody) - 1);
        if tailn.k == ast.K_EXPR_STMT { tailn = tailn.expr };
        if tailn.k == ast.K_RECORD or tailn.k == ast.K_ARRAY {
          __prop_lit_gv(st, tailn, rt, body_t)
        } else if tailn.k == ast.K_SYM or tailn.k == ast.K_FIELD {
          let av = __resolve(st, rt);
          let an = vec.get(st.nodes, av);
          let vtr = __resolve(st, body_t);
          let vtn = vec.get(st.nodes, vtr);
          let gv_key = string.format("{}", [vtr]);
          if an.kind == K_FN and vtn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
            let gv_old = map.get(__fn_generics, gv_key);
            let gv_newv<vec<int>> = vec.new();
            var gvi = 0;
            while gvi < array.len(gv_old) {
              let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
              let gvnv = __var(st);
              let gvnvn = vec.get(st.nodes, gvnv);
              gvnvn.b = gvo.b;
              gvnvn.strict = gvo.strict;
              vec.push(gv_newv, gvnv);
              gvi = gvi + 1
            };
            let gv_newids = vec.to_array(gv_newv);
            let gv_subp<vec<int>> = vec.new();
            gvi = 0;
            while gvi < array.len(vtn.xs) {
              vec.push(gv_subp, __subst_type(st, array.at(vtn.xs, gvi), gv_old, gv_newids, 0));
              gvi = gvi + 1
            };
            let gv_subr = __subst_type(st, vtn.a, gv_old, gv_newids, 0);
            let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
            __unify_hard(st, tailn, gv_inst, rt, "generic function value");
            if map.has(st.fn_pos, gv_key) == 1 {
              let gv_fp_v = map.get(st.fn_pos, gv_key);
              if gv_fp_v is not null {
                let gv_fp = gv_fp_v;
                var gv_caller = "";
                if vec.len(__cur_gen_stack) > 0 {
                  gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
                };
                vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                           args: [],
                                           mod: st.mod_name,
                                           line: tailn.line,
                                           col: tailn.col,
                                           gids: gv_newids,
                                           caller: gv_caller ])
              }
            }
          }
        }
      };
      var tail_body_t = body_t;
      if array.len(bbody) > 0 {
        var tailn_fc = array.at(bbody, array.len(bbody) - 1);
        if tailn_fc.k == ast.K_EXPR_STMT { tailn_fc = tailn_fc.expr };
        tail_body_t = __coerce_to_fn(st, tailn_fc, rt, body_t)
      };
      __unify_hard(st, node, n.a, rt, "return annotation");
      let ret_rp = __result_parts(st, rt);
      let body_rp = __result_parts(st, tail_body_t);
      if ret_rp.ok == 1 and ret_rp.val_t >= 0 and body_rp.ok == 0 {
        let ok_row<arr<str>> = ["1"];
        map.put(st.auto_types, string.format("okt:{}:{}:{}", [st.mod_name, node.line, node.col]), [ok_row]);
        __unify_hard(st, node, ret_rp.val_t, tail_body_t, "return")
      } else {
        __unify_hard(st, node, n.a, tail_body_t, "return")
      };
      if lam_generic == 0 {
        __defer_check(st, node, tail_body_t, "return", [])
      }
    } else if array.len(lrts) > 1 {
      let bk = __kind(st, body_t);
      let allowed<vec<int>> = vec.new();
      var rj = 0;
      while rj < array.len(lrts) {
        vec.push(allowed, __ann_type(st, array.at(lrts, rj)));
        rj = rj + 1
      };
      var okr = 0;
      if bk == K_UNKNOWN or bk == K_VAR { okr = 1 } else {
        rj = 0;
        while rj < array.len(lrts) {
          if __kind(st, __ann_type(st, array.at(lrts, rj))) == bk {
            okr = 1
          };
          rj = rj + 1
        }
      };
      if okr == 0 {
        __hard(st, node, string.format("type mismatch: return ({}) not in allowed set", [__tk_name(bk)]))
      };
      if lam_generic == 0 {
        __defer_check(st, node, body_t, "return", vec.to_array(allowed))
      }
    }
  } else {
    __unify(st, node, n.a, body_t, "return")
  };
  ;; 若无显式标注的 lambda 在自身函数体检查完毕后，所有参数都已被约束为具体类型
  ;; （如 `let g = lmb (x) { f(x) };`），则它不是多态泛型候选，应启用严格调用检查，
  ;; 避免 `g("bad")` 被 `scalar_mix` 误放行。
  if n.strict == 0 and array.len(node.generics) == 0 and array.len(n.xs) > 0 {
    var all_concrete = 1;
    var pci = 0;
    while pci < array.len(n.xs) {
      let pk = __kind(st, array.at(n.xs, pci));
      if pk == K_VAR or pk == K_UNKNOWN { all_concrete = 0 };
      pci = pci + 1
    };
    if all_concrete == 1 {
      n.strict = 1;
      let fnk = string.format("{}", [fn]);
      if map.has(st.fn_pos, fnk) == 1 { map.remove(st.fn_pos, fnk) }
    }
  };
  ctx.ret = old_ret;
  if tp_pushed == 1 { vec.pop(__tparam_active) };
  fn
};

let __if = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, cond:Node, then:record[k:int, line:int, col:int, body:arr<Node>], els:Node?]>)<int> {
  let tcond = __cond_narrow(st, ctx, node.cond);
  var tprev = -2;
  if tcond.ok == 1 {
    tprev = __set_var_type(ctx, tcond.name, __narrow_tids(st, tcond.then_t))
  };
  let cond = __expr(st, ctx, node.cond);
  __need_mask(st, node, cond, B_INT, "if condition");
  if tcond.ok == 1 {
    let then_t = __expr(st, ctx, node.then);
    __restore_var_type(ctx, tcond.name, tprev);
    var returns = 0;
    if node.els is null {
      if node.then.k == ast.K_RETURN or node.then.k == ast.K_BREAK or node.then.k == ast.K_CONTINUE { returns = 1 }
      else if node.then.k == ast.K_BLOCK {
        let tb = node.then.body;
        if array.len(tb) > 0 {
          let lk = array.at(tb, array.len(tb) - 1).k;
          if lk == ast.K_RETURN or lk == ast.K_BREAK or lk == ast.K_CONTINUE { returns = 1 }
        }
      };
      if returns == 1 and tcond.else_ok == 1 {
        __set_var_type(ctx, tcond.name, __narrow_tids(st, tcond.else_t))
      };
      return __join(st, then_t, T_NULL)
    };
    if tcond.else_ok == 1 {
      let etid = __narrow_tids(st, tcond.else_t);
      let eprev = __set_var_type(ctx, tcond.name, etid);
      let else_t = __expr(st, ctx, node.els);
      __restore_var_type(ctx, tcond.name, eprev);
      return __join(st, then_t, else_t)
    };
    let else_t = __expr(st, ctx, node.els);
    return __join(st, then_t, else_t)
  };
  var narrow_name = "";
  var narrow_mode = 0;
  var narrow_inner = -1;
  let c0 = node.cond;
  if c0.k == ast.K_COMPARE {
    if c0.op == "is" or c0.op == "is not" {
      let cl = c0.l;
      let cr = c0.r;
      if cl.k == ast.K_SYM {
        if cr.k == ast.K_NULL {
          let ntid = __lookup(ctx, cl.name);
          if ntid >= 0 {
            let tn = vec.get(st.nodes, __resolve(st, ntid));
            if tn.kind == K_NULLABLE {
              narrow_name = cl.name;
              narrow_inner = tn.a;
              if c0.op == "is" { narrow_mode = 1 } else { narrow_mode = 2 }
            }
          }
        }
      }
    }
  };
  if narrow_mode == 0 {
    let then_t = __expr(st, ctx, node.then);
    if node.els is null { return __join(st, then_t, T_NULL) };
    let else_t = __expr(st, ctx, node.els);
    return __join(st, then_t, else_t)
  };
  var then_type = narrow_inner;
  var else_type = T_NULL;
  if narrow_mode == 1 {
    then_type = T_NULL;
    else_type = narrow_inner
  };
  let then_prev = __set_var_type(ctx, narrow_name, then_type);
  let then_t = __expr(st, ctx, node.then);
  __restore_var_type(ctx, narrow_name, then_prev);
  if node.els is null {
    var returns = 0;
    if node.then.k == ast.K_RETURN or node.then.k == ast.K_BREAK or node.then.k == ast.K_CONTINUE { returns = 1 }
    else if node.then.k == ast.K_BLOCK {
      let tb = node.then.body;
      if array.len(tb) > 0 {
        let lk = array.at(tb, array.len(tb) - 1).k;
        if lk == ast.K_RETURN or lk == ast.K_BREAK or lk == ast.K_CONTINUE { returns = 1 }
      }
    };
    if returns == 1 {
      if narrow_mode == 1 {
        __set_var_type(ctx, narrow_name, narrow_inner)
      } else {
        __set_var_type(ctx, narrow_name, T_NULL)
      }
    };
    return __join(st, then_t, T_NULL)
  };
  let else_prev = __set_var_type(ctx, narrow_name, else_type);
  let else_t = __expr(st, ctx, node.els);
  __restore_var_type(ctx, narrow_name, else_prev);
  __join(st, then_t, else_t)
};

let __while = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, cond:Node, body:record[k:int, line:int, col:int, body:arr<Node>]]>)<int> {
  let cond = __expr(st, ctx, node.cond);
  __need_mask(st, node, cond, B_INT, "while condition");
  __expr(st, ctx, node.body);
  T_NULL
};

let __for = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, mode:str, name:str, iter:Node, body:record[k:int, line:int, col:int, body:arr<Node>], types:arr<NodeType>?]>)<int> {
  let iter_t = __expr(st, ctx, node.iter);
  __need_mask(st, node, iter_t, B_STR | B_ARR | B_REC, "for iterable");
  let ik = __kind(st, iter_t);
  var elem = T_UNKNOWN;
  if ik == K_ARR {
    elem = __elem_type(st, iter_t)
  } else if ik == K_STR {
    elem = T_INT
  } else if ik == K_REC {
    let rid = __resolve(st, iter_t);
    let rn = vec.get(st.nodes, rid);
    let names = rn.ys;
    var has_keys = 0;
    var has_vals = 0;
    var has_slots = 0;
    var has_blocks = 0;
    var has_size = 0;
    var has_buf = 0;
    var has_head = 0;
    var has_len = 0;
    var ni = 0;
    while ni < array.len(names) {
      let nm = array.at(names, ni);
      if nm == "keys" { has_keys = 1 }
      else if nm == "vals" { has_vals = 1 }
      else if nm == "slots" { has_slots = 1 }
      else if nm == "blocks" { has_blocks = 1 }
      else if nm == "size" { has_size = 1 }
      else if nm == "buf" { has_buf = 1 }
      else if nm == "head" { has_head = 1 }
      else if nm == "len" { has_len = 1 };
      ni = ni + 1
    };
    var iter_ok = 0;
    if has_buf == 1 and has_head == 1 and has_len == 1 {
      let bt = __rec_field_type(st, rid, "buf");
      if __kind(st, bt) == K_ARR {
        elem = __elem_type(st, bt);
        iter_ok = 1;
        let fr_row<arr<str>> = ["wire", ""];
        map.put(st.auto_types, string.format("fr:{}:{}:{}", [st.mod_name, node.line, node.col]), [fr_row])
      }
    } else if has_keys == 1 and has_vals == 1 and has_slots == 1 and has_size == 1 {
      let kt = __rec_field_type(st, rid, "keys");
      if __kind(st, kt) == K_ARR {
        elem = __elem_type(st, kt);
        iter_ok = 1
      }
    } else if has_blocks == 1 and has_size == 1 {
      let bt = __rec_field_type(st, rid, "blocks");
      if __kind(st, bt) == K_ARR {
        let inner = __elem_type(st, bt);
        if __kind(st, inner) == K_ARR {
          elem = __elem_type(st, inner);
          iter_ok = 1
        }
      }
    };
    if iter_ok == 0 {
      let src_res = __find_trait_impl_d(st, "Source", rid, 0);
      if src_res.ok == 1 and map.has(src_res.imp, "next") == 1 {
        let fn_tv = map.get(src_res.imp, "next");
        let fn_tid<int> = fn_tv;
        let fn_node = vec.get(st.nodes, __resolve(st, fn_tid));
        if fn_node.kind == K_FN and array.len(fn_node.xs) == 1 {
          let ret_id = __resolve(st, fn_node.a);
          let ret_n = vec.get(st.nodes, ret_id);
          if ret_n.kind == K_REC and array.len(ret_n.ys) == 2 {
            elem = __rec_field_type(st, ret_id, "value")
          };
          let fr_key = string.format("fr:{}:{}:{}", [st.mod_name, node.line, node.col]);
          let fr_row<arr<str>> = ["Source", src_res.key_suffix];
          map.put(st.auto_types, fr_key, [fr_row]);
          iter_ok = 1
        }
      }
    };
    if iter_ok == 0 {
      __hard(st, node, "type mismatch: for iterable (rec)")
    }
  } else {
    elem = __var(st);
    __rule(st, "at", "for", iter_t, T_INT, elem)
  };
  let ftypes_v = node.types;
  if ftypes_v is not null {
    st.mod_has_ann = 1;
    let ftypes = ftypes_v;
    if array.len(ftypes) == 1 {
      let ann = __ann_type(st, array.at(ftypes, 0));
      __unify_hard(st, node, elem, ann, string.format("for variable '{}'", [node.name]));
      let ek = __kind(st, elem);
      if ek == K_VAR or ek == K_UNKNOWN { elem = ann }
    } else if array.len(ftypes) > 1 {
      let ek = __kind(st, elem);
      var ok = 0;
      if ek == K_UNKNOWN or ek == K_VAR { ok = 1 } else {
        var ai = 0;
        while ai < array.len(ftypes) {
          if __kind(st, __ann_type(st, array.at(ftypes, ai))) == ek { ok = 1 };
          ai = ai + 1
        }
      };
      if ok == 0 {
        __hard(st, node, string.format("type mismatch: for variable '{}' ({})",
                                       [node.name, __tk_name(ek)]))
      }
    }
  };
  __push_scope(ctx);
  __declare(ctx, node.name, elem);
  let body_t = __expr(st, ctx, node.body);
  __pop_scope(ctx);
  T_NULL
};

let __match = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, subject:Node, arms:arr<record[k:int, pattern:Node, guard:Node?, body:Node]>]>)<int> {
  let subj = __expr(st, ctx, node.subject);
  let sk = __kind(st, subj);
  let arms = node.arms;
  if array.len(arms) == 0 { return T_NULL };
  var acc = T_UNKNOWN;
  var first = 1;
  var enum_wild = 0;
  let enum_cov<vec<int>> = vec.new();
  let enum_sn = vec.get(st.nodes, __resolve(st, subj));
  var i = 0;
  while i < array.len(arms) {
    let arm = array.at(arms, i);
    let pat = arm.pattern;
    let pk = pat.k;
    var tag_val = 0;
    if pk == ast.K_INT {
      let pn = pat;
      if pn.k == ast.K_INT { tag_val = pn.val }
    };
    if st.strict > 0 and (sk != K_UNKNOWN and sk != K_VAR) {
      if sk == K_ENUM {
        if pk == ast.K_WILD {
          enum_wild = 1
        } else if pk == ast.K_INT {
          var found_et = 0;
          var ei = 0;
          while ei < array.len(enum_sn.xs) {
            let vrid = __resolve(st, array.at(enum_sn.xs, ei));
            let vrn = vec.get(st.nodes, vrid);
            if vrn.kind == K_REC and vrn.a == tag_val { found_et = 1 };
            ei = ei + 1
          };
          if found_et == 0 {
            __hard(st, arm.pattern, string.format("type mismatch: match pattern tag {} not in enum", [tag_val]))
          } else {
            var dup_cov = 0;
            var ci2 = 0;
            while ci2 < vec.len(enum_cov) {
              if vec.get(enum_cov, ci2) == tag_val { dup_cov = 1 };
              ci2 = ci2 + 1
            };
            if dup_cov == 0 { vec.push(enum_cov, tag_val) }
          }
        } else {
          __hard(st, arm.pattern, "type mismatch: enum match pattern must be int tag or _")
        }
      } else {
        var pat_k = -1;
        if pk == ast.K_INT { pat_k = K_INT }
        else if pk == ast.K_FLOAT { pat_k = K_FLOAT }
        else if pk == ast.K_STR { pat_k = K_STR }
        else if pk == ast.K_NULL { pat_k = K_NULL };
        if pat_k >= 0 {
          var ok = 0;
          if pat_k == sk { ok = 1 }
          else if (pat_k == K_INT or pat_k == K_FLOAT) and
                  (sk == K_INT or sk == K_FLOAT) { ok = 1 }
          else if pat_k == K_NULL and (sk == K_NULLABLE or sk == K_NULL) { ok = 1 }
          else if pat_k == K_STR and sk == K_NULLABLE { ok = 1 };
          if ok == 0 {
            __hard(st, arm.pattern, string.format("type mismatch: match pattern ({}) for ({})",
                                                  [__tk_name(pat_k), __tk_name(sk)]))
          }
        }
      }
    };
    if arm.guard is not null {
      let g = __expr(st, ctx, arm.guard);
      __need_mask(st, arm.guard, g, B_INT, "match guard")
    };
    let bt = __expr(st, ctx, arm.body);
    if first == 1 { acc = bt; first = 0 } else { acc = __join(st, acc, bt) };
    i = i + 1
  };
  if st.strict > 0 and sk == K_ENUM and enum_wild == 0 {
    var ei2 = 0;
    while ei2 < array.len(enum_sn.xs) {
      let vrid = __resolve(st, array.at(enum_sn.xs, ei2));
      let vrn = vec.get(st.nodes, vrid);
      if vrn.kind == K_REC {
        var seen_t = 0;
        var ci3 = 0;
        while ci3 < vec.len(enum_cov) {
          if vec.get(enum_cov, ci3) == vrn.a { seen_t = 1 };
          ci3 = ci3 + 1
        };
        if seen_t == 0 {
          __hard(st, node, string.format("type mismatch: non-exhaustive enum match (missing tag {})", [vrn.a]))
        }
      };
      ei2 = ei2 + 1
    }
  };
  acc
};

;; ── 语句与块 ──────────────────────────────────────────────────────────

;; 分析一个块（自己 push/pop 作用域、预声明）。
let __block = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, body:arr<Node>]>)<int> {
  __push_scope(ctx);
  let t = __block_inner(st, ctx, node);
  __pop_scope(ctx);
  t
};

;; 已在当前作用域里（lambda 体等）：只预声明 + 逐条分析，不 push/pop。
let __block_inner = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let node<record[k:int, line:int, col:int, body:arr<Node>]>)<int> {
  let body = node.body;
  __predeclare(st, ctx, body);
  var result = T_NULL;
  let n = array.len(body);
  var i = 0;
  while i < n {
    let s = array.at(body, i);
    if s.k == ast.K_EXPR_STMT {
      if i == n - 1 and s.semi == 0 {
        result = __expr(st, ctx, s.expr)
      } else {
        __stmt(st, ctx, s)
      }
    } else {
      __stmt(st, ctx, s)
    };
    i = i + 1
  };
  result
};

let __stmt = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let ctx<record[scopes:vec<map<str,int>>, ret:int]>,  let s<Node>)<int> {
  if s.k == ast.K_ENUM_DECL { return T_NULL };
  if s.k == ast.K_TYPE_ALIAS { return T_NULL };
  if s.k == ast.K_TRAIT_DECL { return T_NULL };
  if s.k == ast.K_IMPL_DECL {
    let is_inh = s.trait_name == "__inherent";
    let tms_opt = map.get(__trait_decls, s.trait_name);
    if is_inh == 0 and tms_opt is null {
      __hard(st, s, string.format("unknown trait: {}", [s.trait_name]));
      return T_NULL
    };
    var tms<arr<record[name:str, type:NodeType, line:int, col:int]>> = [];
    if is_inh == 0 {
      let tms_v = tms_opt;
      if tms_v is not null { tms = tms_v }
    };
    let tvars<vec<str>> = vec.new();
    __impl_collect_tvars(s.target, s.target_params, tvars);
    let is_gen = vec.len(tvars) > 0;
    let tp_map<map<str,int>> = map.new();
    var tvi = 0;
    while tvi < vec.len(tvars) {
      let tv_nm = vec.get(tvars, tvi);
      let tv_id = __var(st);
      let tv_n = vec.get(st.nodes, tv_id);
      tv_n.poly = 1;
      tv_n.ys = [tv_nm];
      map.put(tp_map, tv_nm, tv_id);
      var bpi = 0;
      while bpi < array.len(s.target_params) {
        if array.at(s.target_params, bpi) == tv_nm {
          map.put(__tvar_traits, string.format("{}", [tv_id]), array.at(s.target_bounds, bpi))
        };
        bpi = bpi + 1
      };
      tvi = tvi + 1
    };
    if is_gen { vec.push(__tparam_active, tp_map) }
    else { __check_known_type_arg(st, s, s.target) };
    let target_t = __ann_type(st, s.target);
    let tnm = __type_name(st, target_t, 0);
    var tparams<arr<str>> = [];
    if map.has(__trait_params, s.trait_name) == 1 {
      tparams = map.get(__trait_params, s.trait_name)
    };
    if array.len(s.trait_args) != array.len(tparams) {
      if is_gen { vec.pop(__tparam_active) };
      __hard(st, s, string.format("type mismatch: trait '{}' expects {} type argument(s), got {}",
                                  [s.trait_name, array.len(tparams), array.len(s.trait_args)]));
      return T_NULL
    };
    map.put(tp_map, "Self", target_t);
    var tpi = 0;
    while tpi < array.len(tparams) {
      map.put(tp_map, array.at(tparams, tpi), __ann_type(st, array.at(s.trait_args, tpi)));
      tpi = tpi + 1
    };
    var key_suffix = tnm;
    var pat_str = tnm;
    var g_tier = 3;
    var g_head = "";
    if is_gen {
      pat_str = __impl_pat_str(s.target, s.target_params);
      key_suffix = string.format("@g:{}", [pat_str]);
      if array.len(s.target.args) == 0 {
        g_tier = 1
      } else {
        g_tier = 2;
        g_head = __impl_pat_head(s.target.name)
      }
    };
    let ikey = string.format("{}:{}", [s.trait_name, key_suffix]);
    var dup = 0;
    if is_gen {
      var di = 0;
      while di < vec.len(__trait_gen_impls) {
        let de = vec.get(__trait_gen_impls, di);
        if de.trait_name == s.trait_name and de.key_suffix == key_suffix { dup = 1; break };
        di = di + 1
      }
    } else if map.has(__trait_impls, ikey) == 1 {
      dup = 1
    };
    if dup == 1 {
      if is_gen { vec.pop(__tparam_active) };
      __hard(st, s, string.format("duplicate trait impl: {}<{}>", [s.trait_name, pat_str]));
      return T_NULL
    };
    let impl_map<map<str,int>> = map.new();
    let seen_m<map<str,int>> = map.new();
    var mi = 0;
    while mi < array.len(s.methods) {
      let m = array.at(s.methods, mi);
      let prev_self_tid = __impl_self_tid;
      __impl_self_tid = target_t;
      let mval_t = __expr(st, ctx, m.value);
      __impl_self_tid = prev_self_tid;
      map.put(seen_m, m.name, mval_t);
      if is_inh == 1 {
        map.put(impl_map, m.name, mval_t);
        if map.has(__trait_method_index, m.name) == 0 {
          map.put(__trait_method_index, m.name, ["__inherent"])
        };
        mi = mi + 1;
        continue
      };
      var found_tm = 0;
      var tmi = 0;
      while tmi < array.len(tms) {
        let tm = array.at(tms, tmi);
        if tm.name == m.name {
          found_tm = 1;
          if is_gen == 0 { vec.push(__tparam_active, tp_map) };
          let exp_t = __ann_type(st, tm.type);
          if is_gen == 0 { vec.pop(__tparam_active) };
          let exp_n = vec.get(st.nodes, __resolve(st, exp_t));
          let act_n = vec.get(st.nodes, __resolve(st, mval_t));
          if exp_n.kind != K_FN or act_n.kind != K_FN {
            __hard(st, s, string.format("type mismatch: trait method '{}' must be a function", [m.name]))
          } else if array.len(exp_n.xs) != array.len(act_n.xs) {
            __hard(st, s, string.format("type mismatch: trait method '{}' arity {} != {}",
                                        [m.name, array.len(act_n.xs), array.len(exp_n.xs)]))
          } else {
            var pi = 0;
            while pi < array.len(exp_n.xs) {
              __unify(st, m.value, array.at(exp_n.xs, pi), array.at(act_n.xs, pi), "trait method param");
              pi = pi + 1
            };
            __unify(st, m.value, exp_n.a, act_n.a, "trait method return")
          };
          map.put(impl_map, m.name, mval_t)
        };
        tmi = tmi + 1
      };
      if found_tm == 0 {
        __hard(st, s, string.format("unknown method '{}' for trait '{}'", [m.name, s.trait_name]))
      };
      mi = mi + 1
    };
    if is_gen { vec.pop(__tparam_active) };
    if is_inh == 0 {
      var rmi = 0;
      while rmi < array.len(tms) {
        let tm = array.at(tms, rmi);
        if map.has(seen_m, tm.name) == 0 {
          __hard(st, s, string.format("missing trait method '{}' in {}<{}>", [tm.name, s.trait_name, pat_str]))
        };
        rmi = rmi + 1
      }
    };
    if is_gen {
      vec.push(__trait_gen_impls, record[
        trait_name: s.trait_name, pat_head: g_head, tier: g_tier, key_suffix: key_suffix,
        arg_types: s.target.args, t_params: s.target_params, t_bounds: s.target_bounds,
        impl_map: impl_map
      ])
    } else {
      map.put(__trait_impls, ikey, impl_map)
    };
    let im_row<arr<str>> = [key_suffix];
    map.put(st.auto_types, string.format("im:{}:{}:{}", [st.mod_name, s.line, s.col]), [im_row]);
    return T_NULL
  };
  if s.k == ast.K_EXPR_STMT {
    __expr(st, ctx, s.expr);
    return T_NULL
  };
  if s.k == ast.K_LET or s.k == ast.K_VAR {
    st.stats.binds = st.stats.binds + 1;
    let tid = __lookup(ctx, s.name);
    if s.types is not null { st.mod_has_ann = 1 };
    var was_strict = 0;
    if s.types is not null {
      if st.strict == 0 { was_strict = 1 };
      st.strict = st.strict + 1
    };
    let vt = __expr(st, ctx, s.value);
    if s.types is not null {
      st.strict = st.strict - 1
    };
    let stypes_v = s.types;
    if stypes_v is not null {
      let stypes = stypes_v;
      if array.len(stypes) != 1 {
        __hard(st, s, string.format("local binding '{}' needs one type, not a type set", [s.name]))
      } else if tid >= 0 {
        __check_known_type_arg(st, s, array.at(stypes, 0));
        let at = __ann_type(st, array.at(stypes, 0));
        let sv = s.value;
        if sv.k == ast.K_RECORD or sv.k == ast.K_ARRAY {
          let atr = __resolve(st, at);
          let atn = vec.get(st.nodes, atr);
          let vtr0 = __resolve(st, vt);
          let vtn0 = vec.get(st.nodes, vtr0);
          if sv.k == ast.K_RECORD and atn.kind == K_REC and vtn0.kind == K_REC {
            if array.len(vtn0.ys) > array.len(atn.ys) {
              var extra_nm = array.at(vtn0.ys, array.len(atn.ys));
              var ei = 0;
              while ei < array.len(vtn0.ys) {
                let fnm = array.at(vtn0.ys, ei);
                var found = 0;
                var ej = 0;
                while ej < array.len(atn.ys) {
                  if array.at(atn.ys, ej) == fnm { found = 1; break };
                  ej = ej + 1
                };
                if found == 0 { extra_nm = fnm; break };
                ei = ei + 1
              };
              __hard(st, s, string.format("type mismatch: binding '{}' has extra field '{}' not in expected record",
                                          [s.name, extra_nm]))
            } else if array.len(vtn0.ys) < array.len(atn.ys) {
              var miss_nm = array.at(atn.ys, array.len(vtn0.ys));
              var mi = 0;
              while mi < array.len(atn.ys) {
                let mnm = array.at(atn.ys, mi);
                var found2 = 0;
                var mj = 0;
                while mj < array.len(vtn0.ys) {
                  if array.at(vtn0.ys, mj) == mnm { found2 = 1; break };
                  mj = mj + 1
                };
                if found2 == 0 { miss_nm = mnm; break };
                mi = mi + 1
              };
              __hard(st, s, string.format("type mismatch: binding '{}' is missing field '{}' required by expected record",
                                          [s.name, miss_nm]))
            };
            var sfi = 0;
            while sfi < array.len(sv.fields) {
              let fld = array.at(sv.fields, sfi);
              let fv = fld.value;
              if fv.k == ast.K_SYM or fv.k == ast.K_FIELD {
                var ex_i = -1;
                var ex_j = 0;
                while ex_j < array.len(atn.ys) and ex_i < 0 {
                  if array.at(atn.ys, ex_j) == fld.name { ex_i = ex_j };
                  ex_j = ex_j + 1
                };
                var ac_i = -1;
                var ac_j = 0;
                while ac_j < array.len(vtn0.ys) and ac_i < 0 {
                  if array.at(vtn0.ys, ac_j) == fld.name { ac_i = ac_j };
                  ac_j = ac_j + 1
                };
                if ex_i >= 0 and ac_i >= 0 {
                  __record_gv(st, fv, array.at(atn.xs, ex_i), array.at(vtn0.xs, ac_i))
                }
              };
              sfi = sfi + 1
            }
          } else if sv.k == ast.K_ARRAY and atn.kind == K_ARR and vtn0.kind == K_ARR {
            var sei = 0;
            while sei < array.len(sv.elements) {
              let el = array.at(sv.elements, sei);
              if el.k == ast.K_SYM or el.k == ast.K_FIELD {
                __record_gv(st, el, atn.a, vtn0.a)
              };
              sei = sei + 1
            }
          }
        } else if sv.k == ast.K_SYM or sv.k == ast.K_FIELD {
          let av = __resolve(st, at);
          let an = vec.get(st.nodes, av);
          let vtr = __resolve(st, vt);
          let vtn = vec.get(st.nodes, vtr);
          let gv_key = string.format("{}", [vtr]);
          if an.kind == K_FN and vtn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
            let gv_old = map.get(__fn_generics, gv_key);
            let gv_newv<vec<int>> = vec.new();
            var gvi = 0;
            while gvi < array.len(gv_old) {
              let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
              let gvnv = __var(st);
              let gvnvn = vec.get(st.nodes, gvnv);
              gvnvn.b = gvo.b;
              gvnvn.strict = gvo.strict;
              vec.push(gv_newv, gvnv);
              gvi = gvi + 1
            };
            let gv_newids = vec.to_array(gv_newv);
            let gv_subp<vec<int>> = vec.new();
            gvi = 0;
            while gvi < array.len(vtn.xs) {
              vec.push(gv_subp, __subst_type(st, array.at(vtn.xs, gvi), gv_old, gv_newids, 0));
              gvi = gvi + 1
            };
            let gv_subr = __subst_type(st, vtn.a, gv_old, gv_newids, 0);
            let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
            __unify_hard(st, sv, gv_inst, at, "generic function value");
            if map.has(st.fn_pos, gv_key) == 1 {
              let gv_fp_v = map.get(st.fn_pos, gv_key);
              if gv_fp_v is not null {
                let gv_fp = gv_fp_v;
                var gv_caller = "";
                if vec.len(__cur_gen_stack) > 0 {
                  gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
                };
                vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                           args: [],
                                           mod: st.mod_name,
                                           line: sv.line,
                                           col: sv.col,
                                           gids: gv_newids,
                                           caller: gv_caller ])
              }
            }
          }
        };
        let vt_coerced = __coerce_to_fn(st, s.value, at, vt);
        __unify_hard(st, s, tid, at, string.format("annotation '{}'", [s.name]));
        __unify_hard(st, s, tid, vt_coerced, string.format("binding '{}'", [s.name]));
        __defer_check(st, s, vt_coerced, string.format("binding '{}'", [s.name]), [])
      }
    } else if tid >= 0 {
      if array.len(s.name) > 9 and string.slice(s.name, 0, 9) == "__fl_cur_" {
        null
      } else {
        __unify(st, s, tid, vt, string.format("binding '{}'", [s.name]))
      }
    };
    return T_NULL
  };
  if s.k == ast.K_ASSIGN {
    let target = s.target;
    let vt = __expr(st, ctx, s.value);
    if target.k == ast.K_SYM {
      let tid = __lookup(ctx, target.name);
      if tid < 0 {
        __err_node(st, target, string.format("unbound symbol: {}", [target.name]))
      } else {
        let sv = s.value;
        if sv.k == ast.K_RECORD or sv.k == ast.K_ARRAY {
          __prop_lit_gv(st, sv, tid, vt)
        } else if sv.k == ast.K_SYM or sv.k == ast.K_FIELD {
          let av = __resolve(st, tid);
          let an = vec.get(st.nodes, av);
          let vtr = __resolve(st, vt);
          let vtn = vec.get(st.nodes, vtr);
          let gv_key = string.format("{}", [vtr]);
          if an.kind == K_FN and vtn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
            let gv_old = map.get(__fn_generics, gv_key);
            let gv_newv<vec<int>> = vec.new();
            var gvi = 0;
            while gvi < array.len(gv_old) {
              let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
              let gvnv = __var(st);
              let gvnvn = vec.get(st.nodes, gvnv);
              gvnvn.b = gvo.b;
              gvnvn.strict = gvo.strict;
              vec.push(gv_newv, gvnv);
              gvi = gvi + 1
            };
            let gv_newids = vec.to_array(gv_newv);
            let gv_subp<vec<int>> = vec.new();
            gvi = 0;
            while gvi < array.len(vtn.xs) {
              vec.push(gv_subp, __subst_type(st, array.at(vtn.xs, gvi), gv_old, gv_newids, 0));
              gvi = gvi + 1
            };
            let gv_subr = __subst_type(st, vtn.a, gv_old, gv_newids, 0);
            let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
            __unify_hard(st, sv, gv_inst, tid, "generic function value");
            if map.has(st.fn_pos, gv_key) == 1 {
              let gv_fp_v = map.get(st.fn_pos, gv_key);
              if gv_fp_v is not null {
                let gv_fp = gv_fp_v;
                var gv_caller = "";
                if vec.len(__cur_gen_stack) > 0 {
                  gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
                };
                vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                           args: [],
                                           mod: st.mod_name,
                                           line: sv.line,
                                           col: sv.col,
                                           gids: gv_newids,
                                           caller: gv_caller ])
              }
            }
          }
        };
        let vt_asgn = __coerce_to_fn(st, s.value, tid, vt);
        if st.strict > 0 {
          __unify_hard(st, s, tid, vt_asgn, string.format("assign '{}'", [target.name]))
        } else {
          __unify(st, s, tid, vt_asgn, string.format("assign '{}'", [target.name]))
        }
      }
    } else if target.k == ast.K_FIELD {
      let rt = __expr(st, ctx, target.recv);
      let r = __resolve(st, rt);
      let n = vec.get(st.nodes, r);
      if n.kind == K_REC {
        let names = n.ys;
        var i = 0;
        var found = 0;
        while i < array.len(names) {
          if array.at(names, i) == target.name {
            let field_tid = array.at(n.xs, i);
            let sv = s.value;
            if sv.k == ast.K_SYM or sv.k == ast.K_FIELD {
              let av = __resolve(st, field_tid);
              let an = vec.get(st.nodes, av);
              let vtr = __resolve(st, vt);
              let vtn = vec.get(st.nodes, vtr);
              let gv_key = string.format("{}", [vtr]);
              if an.kind == K_FN and vtn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
                let gv_old = map.get(__fn_generics, gv_key);
                let gv_newv<vec<int>> = vec.new();
                var gvi = 0;
                while gvi < array.len(gv_old) {
                  let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
                  let gvnv = __var(st);
                  let gvnvn = vec.get(st.nodes, gvnv);
                  gvnvn.b = gvo.b;
                  gvnvn.strict = gvo.strict;
                  vec.push(gv_newv, gvnv);
                  gvi = gvi + 1
                };
                let gv_newids = vec.to_array(gv_newv);
                let gv_subp<vec<int>> = vec.new();
                gvi = 0;
                while gvi < array.len(vtn.xs) {
                  vec.push(gv_subp, __subst_type(st, array.at(vtn.xs, gvi), gv_old, gv_newids, 0));
                  gvi = gvi + 1
                };
                let gv_subr = __subst_type(st, vtn.a, gv_old, gv_newids, 0);
                let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
                __unify_hard(st, sv, gv_inst, field_tid, "generic function value");
                if map.has(st.fn_pos, gv_key) == 1 {
                  let gv_fp_v = map.get(st.fn_pos, gv_key);
                  if gv_fp_v is not null {
                    let gv_fp = gv_fp_v;
                    var gv_caller = "";
                    if vec.len(__cur_gen_stack) > 0 {
                      gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
                    };
                    vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                               args: [],
                                               mod: st.mod_name,
                                               line: sv.line,
                                               col: sv.col,
                                               gids: gv_newids,
                                               caller: gv_caller ])
                  }
                }
              }
            };
            let vt_fld = __coerce_to_fn(st, s.value, field_tid, vt);
            if st.strict > 0 {
              __unify_hard(st, s, field_tid, vt_fld,
                           string.format("field '{}'", [target.name]))
            } else {
              __unify(st, s, field_tid, vt,
                      string.format("field '{}'", [target.name]))
            };
            map.put(st.fmap, string.format("{}:{}:{}",
                                           [st.mod_name, target.line,
                                            target.col]), i);
            found = 1;
            i = array.len(names)
          } else {
            i = i + 1
          }
        };
        if found == 0 {
          if st.strict > 0 {
            __hard(st, target, string.format("type mismatch: record has no field '{}'", [target.name]))
          };
          __bump_mismatch(st)
        }
      } else if n.kind == K_VAR {
        __constrain(st, r, B_REC, target, "field receiver");
        vec.push(st.pending_fields,
                 record[ recv: r, name: target.name, mod: st.mod_name,
                         line: target.line, col: target.col ])
      } else if n.kind != K_UNKNOWN {
        if st.strict > 0 {
          __hard(st, target, string.format("type mismatch: field receiver ({})", [__tk_name(n.kind)]))
        };
        __bump_mismatch(st)
      }
    } else if target.k == ast.K_INDEX {
      let rt = __expr(st, ctx, target.recv);
      let it = __expr(st, ctx, target.index);
      __need_mask(st, target, it, B_INT, "index");
      __need_mask(st, target, rt, B_ARR, "index receiver");
      let rk = __kind(st, rt);
      if rk == K_ARR {
        if st.strict > 0 {
          __unify_hard(st, s, __elem_type(st, rt), vt, "index assign")
        } else {
          __unify(st, s, __elem_type(st, rt), vt, "index assign")
        }
      } else {
        let e = __var(st);
        __rule(st, "at", "[]", rt, it, e);
        __unify(st, s, e, vt, "index assign")
      }
    };
    return T_NULL
  };
  if s.k == ast.K_RETURN {
    if s.value is null {
      if ctx.ret >= 0 {
        if st.strict > 0 {
          __unify_hard(st, s, ctx.ret, T_NULL, "return")
        } else {
          __unify(st, s, ctx.ret, T_NULL, "return")
        }
      }
    } else {
      let vt = __expr(st, ctx, s.value);
      if ctx.ret >= 0 {
        let sv0 = s.value;
        if sv0 is not null {
        let sv = sv0;
        if sv.k == ast.K_RECORD or sv.k == ast.K_ARRAY {
          __prop_lit_gv(st, sv, ctx.ret, vt)
        } else if sv.k == ast.K_SYM or sv.k == ast.K_FIELD {
          let av = __resolve(st, ctx.ret);
          let an = vec.get(st.nodes, av);
          let vtr = __resolve(st, vt);
          let vtn = vec.get(st.nodes, vtr);
          let gv_key = string.format("{}", [vtr]);
          if an.kind == K_FN and vtn.kind == K_FN and map.has(__fn_generics, gv_key) == 1 {
            let gv_old = map.get(__fn_generics, gv_key);
            let gv_newv<vec<int>> = vec.new();
            var gvi = 0;
            while gvi < array.len(gv_old) {
              let gvo = vec.get(st.nodes, __resolve(st, array.at(gv_old, gvi)));
              let gvnv = __var(st);
              let gvnvn = vec.get(st.nodes, gvnv);
              gvnvn.b = gvo.b;
              gvnvn.strict = gvo.strict;
              vec.push(gv_newv, gvnv);
              gvi = gvi + 1
            };
            let gv_newids = vec.to_array(gv_newv);
            let gv_subp<vec<int>> = vec.new();
            gvi = 0;
            while gvi < array.len(vtn.xs) {
              vec.push(gv_subp, __subst_type(st, array.at(vtn.xs, gvi), gv_old, gv_newids, 0));
              gvi = gvi + 1
            };
            let gv_subr = __subst_type(st, vtn.a, gv_old, gv_newids, 0);
            let gv_inst = __fn(st, vec.to_array(gv_subp), gv_subr, 0);
            __unify_hard(st, sv, gv_inst, ctx.ret, "generic function value");
            if map.has(st.fn_pos, gv_key) == 1 {
              let gv_fp_v = map.get(st.fn_pos, gv_key);
              if gv_fp_v is not null {
                let gv_fp = gv_fp_v;
                var gv_caller = "";
                if vec.len(__cur_gen_stack) > 0 {
                  gv_caller = vec.get(__cur_gen_stack, vec.len(__cur_gen_stack) - 1)
                };
                vec.push(st.calls, record[ key: gv_fp.key, n: 0,
                                           args: [],
                                           mod: st.mod_name,
                                           line: sv.line,
                                           col: sv.col,
                                           gids: gv_newids,
                                           caller: gv_caller ])
              }
            }
          }
        };
        };
        var vt_ret = vt;
        let sv_r0 = s.value;
        if sv_r0 is not null { vt_ret = __coerce_to_fn(st, sv_r0, ctx.ret, vt) };
        let cr_rp = __result_parts(st, ctx.ret);
        let vr_rp = __result_parts(st, vt_ret);
        if cr_rp.ok == 1 and cr_rp.val_t >= 0 and vr_rp.ok == 0 {
          let ok_row<arr<str>> = ["1"];
          map.put(st.auto_types, string.format("ok:{}:{}:{}", [st.mod_name, s.line, s.col]), [ok_row]);
          if st.strict > 0 {
            __unify_hard(st, s, cr_rp.val_t, vt_ret, "return")
          } else {
            __unify(st, s, cr_rp.val_t, vt_ret, "return")
          }
        } else if st.strict > 0 {
          __unify_hard(st, s, ctx.ret, vt_ret, "return")
        } else {
          __unify(st, s, ctx.ret, vt_ret, "return")
        }
      }
    };
    return T_NULL
  };
  if s.k == ast.K_BREAK or s.k == ast.K_CONTINUE { return T_NULL };
  __err_node(st, s, string.format("typecheck: unhandled stmt {}", [ast.kind_name(s.k)]));
  T_NULL
};

;; ── 模块与入口 ────────────────────────────────────────────────────────

let __analyze_module = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>,  let info<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>)<null> {
  st.mod_name = info.name;
  var is_std = 0;
  if array.len(info.name) >= 4 and string.slice(info.name, 0, 4) == "std/" {
    is_std = 1
  };
  var strict_base = 0;
  if st.strict_all == 2 { strict_base = 1 }
  else if st.strict_all == 1 and is_std == 0 { strict_base = 1 };
  let node_start = vec.len(st.nodes);
  st.strict = strict_base;
  st.mod_mismatches = 0;
  st.mod_has_ann = 0;
  st.map_mod_tid = -1;
  let mmod = map.get(st.mods, "std/core/map");
  if mmod != null { st.map_mod_tid = mmod };
  st.record_mod_tid = -1;
  let rmod = map.get(st.mods, "std/core/record");
  if rmod != null { st.record_mod_tid = rmod };
  st.array_mod_tid = -1;
  let amod = map.get(st.mods, "std/core/array");
  if amod != null { st.array_mod_tid = amod };
  st.type_mod_tid = -1;
  let tmod = map.get(st.mods, "std/core/type");
  if tmod != null { st.type_mod_tid = tmod };
  st.string_mod_tid = -1;
  let smod = map.get(st.mods, "std/core/string");
  if smod != null { st.string_mod_tid = smod };
  st.vec_mod_tid = -1;
  let vmod = map.get(st.mods, "std/core/vec");
  if vmod != null { st.vec_mod_tid = vmod };
  st.io_mod_tid = -1;
  let imod = map.get(st.mods, "std/core/io");
  if imod != null { st.io_mod_tid = imod };
  st.fs_mod_tid = -1;
  let fmod = map.get(st.mods, "std/core/fs");
  if fmod != null { st.fs_mod_tid = fmod };
  st.gc_mod_tid = -1;
  let gmod = map.get(st.mods, "std/core/gc");
  if gmod != null { st.gc_mod_tid = gmod };
  st.option_mod_tid = -1;
  let omod = map.get(st.mods, "std/core/option");
  if omod != null { st.option_mod_tid = omod };
  st.sigs = map.new();
  let ctx = __ctx(info.name, -1);
  __push_scope(ctx);
  let body = info.ast.statements;
  var pi = 0;
  while pi < array.len(body) {
    let ps = array.at(body, pi);
    if ps.k == ast.K_LET {
      let pv = ps.value;
      if pv.k == ast.K_INT {
        map.put(__const_cache,
                string.format("{}:{}", [info.name, ps.name]), pv.val)
      }
    };
    pi = pi + 1
  };
  pi = 0;
  while pi < array.len(body) {
    let ps = array.at(body, pi);
    if ps.k == ast.K_ENUM_DECL {
      if array.len(ps.params) > 0 {
        if map.has(__genum_cache, ps.name) == 0 {
          map.put(__genum_cache, ps.name,
                  record[ params: ps.params, variants: ps.variants,
                          bounds: ps.param_bounds ])
        }
      } else {
        __register_enum(st, ps)
      }
    };
    pi = pi + 1
  };
  pi = 0;
  while pi < array.len(body) {
    let ps = array.at(body, pi);
    if ps.k == ast.K_TRAIT_DECL {
      map.put(__trait_decls, ps.name, ps.methods);
      map.put(__trait_params, ps.name, ps.params);
      var tmi = 0;
      while tmi < array.len(ps.methods) {
        let tm = array.at(ps.methods, tmi);
        let cur_arr = map.get(__trait_method_index, tm.name);
        if cur_arr is null {
          map.put(__trait_method_index, tm.name, [ps.name])
        } else if __trait_str_in(cur_arr, ps.name) == 0 {
          let nv<vec<str>> = vec.new();
          var ci2 = 0;
          while ci2 < array.len(cur_arr) {
            vec.push(nv, array.at(cur_arr, ci2));
            ci2 = ci2 + 1
          };
          vec.push(nv, ps.name);
          map.put(__trait_method_index, tm.name, vec.to_array(nv))
        };
        tmi = tmi + 1
      }
    } else if ps.k == ast.K_TYPE_ALIAS {
      if ps.type.name == "__typeset" {
        var cm = 0;
        var ci = 0;
        while ci < array.len(ps.type.args) {
          cm = cm | __bound_mask(array.at(ps.type.args, ci));
          ci = ci + 1
        };
        map.put(__concept_mask, ps.name, cm)
      } else if ps.is_new == 1 and array.len(ps.params) > 0 {
        map.put(__gnew_cache, ps.name,
                record[ params: ps.params, body: ps.type,
                        bounds: ps.param_bounds ])
      } else if ps.is_new == 1 {
        let uid = __new_node(st, K_NEWTYPE, 0, 0, [], []);
        let ut = __ann_type(st, ps.type);
        let un = vec.get(st.nodes, uid);
        un.a = ut;
        map.put(__newtype_cache, ps.name, uid)
      } else {
        map.put(__galias_cache, ps.name,
                record[ params: ps.params, body: ps.type,
                        bounds: ps.param_bounds ])
      }
    };
    pi = pi + 1
  };
  __predeclare(st, ctx, body);
  var i = 0;
  while i < array.len(body) {
    __stmt(st, ctx, array.at(body, i));
    i = i + 1
  };
  ;; 模块记录：exports 顺序的字段名 → 顶层绑定类型。
  let exports = info.exports;
  let types<vec<int>> = vec.new();
  i = 0;
  while i < array.len(exports) {
    let name = array.at(exports, i);
    let tid = __lookup(ctx, name);
    if tid < 0 { vec.push(types, T_UNKNOWN) } else { vec.push(types, tid) };
    i = i + 1
  };
  let record_t = __rec(st, exports, vec.to_array(types));
  map.put(st.mods, info.name, record_t);
  if st.mod_mismatches > 0 and (st.mod_has_ann == 1 or strict_base == 1) {
    if st.mod_has_ann == 1 {
      __hard_plain(st, string.format("type mismatch: annotated module has {} mismatch(es)",
                                     [st.mod_mismatches]))
    } else {
      __hard_plain(st, string.format("type mismatch: strict module has {} mismatch(es)",
                                     [st.mod_mismatches]))
    }
  };
  vec.push(st.mod_ranges, record[ mod: info.name, start: node_start,
                                  end: vec.len(st.nodes), strict: strict_base ]);
  st.strict = 0;
  __pop_scope(ctx);
  null
};

;; 一个类型是否"完全具体"（递归：arr 元素、rec 字段、fn 参数与返回都具体）。
let __fully = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let id<int>)<int> {
  __fully_d(st, id, 0)
};

let __fully_d = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let id<int>, let depth<int>)<int> {
  if depth > 25 { return 0 };
  let r = __resolve(st, id);
  let n = vec.get(st.nodes, r);
  let k = n.kind;
  if k == K_UNKNOWN or k == K_VAR { return 0 };
  if k == K_ARR {
    return __fully_d(st, n.a, depth + 1)
  };
  if k == K_REC {
    var i = 0;
    while i < array.len(n.xs) {
      if __fully_d(st, array.at(n.xs, i), depth + 1) == 0 { return 0 };
      i = i + 1
    };
    return 1
  };
  if k == K_NULLABLE {
    return __fully_d(st, n.a, depth + 1)
  };
  if k == K_FN {
    if __fully_d(st, n.a, depth + 1) == 0 { return 0 };
    var i = 0;
    while i < array.len(n.xs) {
      if __fully_d(st, array.at(n.xs, i), depth + 1) == 0 { return 0 };
      i = i + 1
    };
    return 1
  };
  1
};

let __type_name = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>, let tid<int>, let depth<int>)<str> {
  if depth > 14 { return string.format("#{}", [__resolve(st, tid)]) };
  let r = __resolve(st, tid);
  let n = vec.get(st.nodes, r);
  if n.kind == K_INT { return __prim_name_i(n.a) };
  if n.kind == K_FLOAT { return __prim_name_f(n.a) };
  if n.kind == K_STR { return "str" };
  if n.kind == K_NULL { return "null" };
  if n.kind == K_HANDLE { return "handle" };
  if n.kind == K_ARR {
    let e = __type_name(st, n.a, depth + 1);
    if e == "" { return "" };
    return string.format("arr<{}>", [e])
  };
  if n.kind == K_OPTION {
    let e = __type_name(st, n.a, depth + 1);
    if e == "" { return "" };
    return string.format("option<{}>", [e])
  };
  if n.kind == K_NULLABLE {
    let e = __type_name(st, n.a, depth + 1);
    if e == "" { return "" };
    return string.format("{}?", [e])
  };
  if n.kind == K_FN {
    let parts<vec<str>> = vec.new();
    var pi = 0;
    while pi < array.len(n.xs) {
      let e = __type_name(st, array.at(n.xs, pi), depth + 1);
      if e == "" { return "" };
      vec.push(parts, e);
      pi = pi + 1
    };
    let rt = __type_name(st, n.a, depth + 1);
    if rt == "" { return "" };
    return string.format("fn({})<{}>", [string.join(vec.to_array(parts), ","), rt])
  };
  if n.kind == K_REC {
    let parts<vec<str>> = vec.new();
    var ri = 0;
    while ri < array.len(n.xs) {
      let e = __type_name(st, array.at(n.xs, ri), depth + 1);
      if e == "" { return "" };
      var fn = "";
      if ri < array.len(n.ys) { fn = array.at(n.ys, ri) };
      vec.push(parts, string.format("{}:{}", [fn, e]));
      ri = ri + 1
    };
    return string.format("rec{{{}}}", [string.join(vec.to_array(parts), ",")])
  };
  if n.kind == K_ENUM {
    let parts<vec<str>> = vec.new();
    var ei = 0;
    while ei < array.len(n.xs) {
      let e = __type_name(st, array.at(n.xs, ei), depth + 1);
      if e == "" { return "" };
      vec.push(parts, e);
      ei = ei + 1
    };
    return string.format("enum[{}]", [string.join(vec.to_array(parts), ";")])
  };
  if n.kind == K_NEWTYPE {
    let e = __type_name(st, n.a, depth + 1);
    if e == "" { return "" };
    return string.format("new<#{}:{}>", [r, e])
  };
  if n.kind == K_VAR {
    if n.poly == 1 and array.len(n.ys) > 0 { return array.at(n.ys, 0) };
    return ""
  };
  ""
};

let __summary = lmb (let st<record[nodes:vec<record[kind:int, a:int, b:int, xs:arr<int>, ys:arr<str>, strict:int, allowed:arr<arr<int>>, poly:int]>, errors:vec<str>, hard:vec<str>, strict:int, strict_all:int, mod_mismatches:int, mod_has_ann:int, map_mod_tid:int, record_mod_tid:int, array_mod_tid:int, type_mod_tid:int, string_mod_tid:int, vec_mod_tid:int, io_mod_tid:int, fs_mod_tid:int, gc_mod_tid:int, option_mod_tid:int, fn_pos:map<str,record[key:str, n:int]>, calls:vec<record[key:str, n:int, args:arr<int>, mod:str, line:int, col:int, gids:arr<int>, caller:str]>, auto_types:map<str,arr<arr<str>>>, checks:vec<record[mod:str, line:int, col:int, tid:int, what:str, allowed:arr<int>]>, rules:vec<record[kind:str, op:str, a:int, b:int, out:int]>, mod_ranges:vec<record[mod:str, start:int, end:int, strict:int]>, mods:map<str,int>, mod_name:str, sigs:map<str,int>, fmap:map<str,int>, pending_fields:vec<record[recv:int, name:str, mod:str, line:int, col:int]>, stats:record[exprs:int, binds:int, calls:int, fields:int, lams:int, unknowns:int, mismatches:int]]>)<record[node_count:int, concrete_nodes:int, full_nodes:int, fn_all:int, fn_full:int, errors:int, exprs:int, binds:int, calls:int, fields:int, lams:int, mismatches:int, hard_errors:int, hard_lines:arr<str>, auto_types:map<str,arr<arr<str>>>, error_lines:arr<str>, field_types:map<str,int>]> {
  var concrete = 0;
  var full = 0;
  var fn_full = 0;
  var fn_all = 0;
  var i = 0;
  while i < vec.len(st.nodes) {
    let nd = vec.get(st.nodes, i);
    let k = nd.kind;
    if k == K_ARR or k == K_REC or k == K_FN { concrete = concrete + 1 };
    if k == K_FN { fn_all = fn_all + 1 };
    if (k == K_ARR or k == K_REC or k == K_FN) and __fully(st, i) == 1 {
      full = full + 1;
      if k == K_FN { fn_full = fn_full + 1 }
    };
    i = i + 1
  };
  let result = record[
    node_count: vec.len(st.nodes), concrete_nodes: concrete,
    full_nodes: full, fn_all: fn_all, fn_full: fn_full,
    errors: vec.len(st.errors), exprs: st.stats.exprs, binds: st.stats.binds,
    calls: st.stats.calls, fields: st.stats.fields, lams: st.stats.lams,
    mismatches: st.stats.mismatches,
    hard_errors: vec.len(st.hard),
    hard_lines: vec.to_array(st.hard),
    auto_types: st.auto_types,
    error_lines: vec.to_array(st.errors),
    field_types: st.fmap
  ];
  ;; 分析结束后释放模块级缓存，避免 lower/emit 阶段仍长期占用 AST/类型结构。
  map.clear(__alias_cache);
  map.clear(__galias_cache);
  map.clear(__galias_inst);
  map.clear(__newtype_cache);
  map.clear(__concept_mask);
  map.clear(__gnew_cache);
  map.clear(__gnew_inst);
  map.clear(__genum_cache);
  map.clear(__genum_inst);
  map.clear(__const_cache);
  map.clear(__tparam_cache);
  map.clear(__fn_generics);
  result
};

;; 对外入口：order 是 modules.resolve 的模块数组（依赖在前）。
let __subst_tnames = lmb (let s<str>, let from<arr<str>>, let to<arr<str>>)<str> {
  var res = s;
  var i = 0;
  while i < array.len(from) and i < array.len(to) {
    let old = array.at(from, i);
    let neu = array.at(to, i);
    if old != neu and string.find(neu, old, 0) < 0 {
      let olen = array.len(string.bytes(old));
      if olen > 0 {
        var go = 1;
        while go == 1 {
          let idx = string.find(res, old, 0);
          if idx < 0 {
            go = 0
          } else {
            let left = string.slice(res, 0, idx);
            let rlen = array.len(string.bytes(res));
            let right = string.slice(res, idx + olen, rlen);
            res = string.join([left, neu, right], "")
          }
        }
      }
    };
    i = i + 1
  };
  res
};

let analyze = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>,  let strict_all<int>)<record[node_count:int, concrete_nodes:int, full_nodes:int, fn_all:int, fn_full:int, errors:int, exprs:int, binds:int, calls:int, fields:int, lams:int, mismatches:int, hard_errors:int, hard_lines:arr<str>, auto_types:map<str,arr<arr<str>>>, error_lines:arr<str>, field_types:map<str,int>]> {
  let st = __state();
  st.strict_all = strict_all;
  map.clear(__alias_cache);
  map.clear(__galias_cache);
  map.clear(__galias_inst);
  map.clear(__newtype_cache);
  map.clear(__concept_mask);
  map.clear(__gnew_cache);
  map.clear(__gnew_inst);
  map.clear(__genum_cache);
  map.clear(__genum_inst);
  map.clear(__const_cache);
  map.clear(__tparam_cache);
  map.clear(__fn_generics);
  map.clear(__gen_names);
  map.clear(__hard_seen);
  __cur_gen_stack = vec.new();
  var i = 0;
  while i < array.len(order) {
    __analyze_module(st, array.at(order, i));
    i = i + 1
  };
  __solve_rules(st);
  var ri = 0;
  while ri < vec.len(st.mod_ranges) {
    let mr = vec.get(st.mod_ranges, ri);
    if mr.strict == 1 {
      var unresolved = 0;
      var ni = mr.start;
      while ni < mr.end {
        let nn = vec.get(st.nodes, __resolve(st, ni));
        if nn.kind == K_VAR and nn.poly == 0 { unresolved = unresolved + 1 };
        ni = ni + 1
      };
      if unresolved > 0 and vec.len(st.hard) < 100 {
        vec.push(st.hard, string.format("{}:1:1: type mismatch: strict module has {} unresolved type(s)",
                                        [mr.mod, unresolved]))
      }
    };
    ri = ri + 1
  };
  ;; 未标注顶层 lambda 的调用点类型收集：某形参出现多种具体标量类型时
  ;; 生成类型集合，供 lower 自动特化。
  let ac<map<str,vec<vec<str>>>> = map.new();
  let aorder<vec<str>> = vec.new();
  let calls_arr = vec.to_array(st.calls);
  var ci0 = 0;
  while ci0 < array.len(calls_arr) {
    let cr = array.at(calls_arr, ci0);
    if map.has(ac, cr.key) == 0 {
      let doms<vec<vec<str>>> = vec.new();
      var di = 0;
      while di < cr.n {
        let d0<vec<str>> = vec.new(); vec.push(doms, d0);
        di = di + 1
      };
      map.put(ac, cr.key, doms);
      vec.push(aorder, cr.key)
    };
    let doms2 = map.get(ac, cr.key);
    var aj = 0;
    while aj < cr.n and aj < array.len(cr.args) {
      var nm = __type_name(st, array.at(cr.args, aj), 0);
      if nm != "" {
        let dv = vec.get(doms2, aj);
        var found = 0;
        var x = 0;
        while x < vec.len(dv) {
          if vec.get(dv, x) == nm { found = 1 };
          x = x + 1
        };
        if found == 0 { vec.push(dv, nm) }
      };
      aj = aj + 1
    };
    let cparts<vec<str>> = vec.new();
    var cok = 1;
    aj = 0;
    while aj < array.len(cr.args) {
      let cnm = __type_name(st, array.at(cr.args, aj), 0);
      if cnm == "" { cok = 0 } else { vec.push(cparts, cnm) };
      aj = aj + 1
    };
    if cok == 1 and vec.len(cparts) > 0 {
      let crows<vec<arr<str>>> = vec.new();
      var cj = 0;
      while cj < vec.len(cparts) {
        let one<arr<str>> = [vec.get(cparts, cj)];
        vec.push(crows, one);
        cj = cj + 1
      };
      map.put(st.auto_types, string.format("c:{}:{}:{}", [cr.mod, cr.line, cr.col]), vec.to_array(crows))
    };
    if array.len(cr.gids) > 0 {
      let gparts<vec<str>> = vec.new();
      var gok = 1;
      var gi = 0;
      while gi < array.len(cr.gids) {
        let gnm = __type_name(st, array.at(cr.gids, gi), 0);
        if gnm == "" { gok = 0 } else { vec.push(gparts, gnm) };
        gi = gi + 1
      };
      if gok == 1 and vec.len(gparts) > 0 {
        let grows<vec<arr<str>>> = vec.new();
        gi = 0;
        while gi < vec.len(gparts) {
          let one<arr<str>> = [vec.get(gparts, gi)];
          vec.push(grows, one);
          gi = gi + 1
        };
        map.put(st.auto_types, string.format("t:{}:{}:{}", [cr.mod, cr.line, cr.col]), vec.to_array(grows));
        map.put(st.auto_types, string.format("tg:{}:{}:{}:{}", [cr.key, cr.mod, cr.line, cr.col]), vec.to_array(grows))
      }
    };
    ci0 = ci0 + 1
  };
  var oi = 0;
  while oi < vec.len(aorder) {
    let key = vec.get(aorder, oi);
    let doms = map.get(ac, key);
    var multi = 0;
    var all_ok = 1;
    var pi = 0;
    while pi < vec.len(doms) {
      let dv = vec.get(doms, pi);
      if vec.len(dv) == 0 { all_ok = 0 };
      if vec.len(dv) > 1 { multi = 1 };
      pi = pi + 1
    };
    if all_ok == 1 and (multi == 1 or string.find(key, "g:", 0) == 0) {
      let out<vec<arr<str>>> = vec.new();
      pi = 0;
      while pi < vec.len(doms) {
        vec.push(out, vec.to_array(vec.get(doms, pi)));
        pi = pi + 1
      };
      map.put(st.auto_types, key, vec.to_array(out))
    };
    oi = oi + 1
  };
  ;; 泛型实参无法推断：调用结束后仍有非泛型未知类型变量时，在调用点报错。
  let amb_calls = vec.to_array(st.calls);
  var ambi = 0;
  while ambi < array.len(amb_calls) {
    let acr = array.at(amb_calls, ambi);
    if array.len(acr.gids) > 0 {
      var bad_inf = 0;
      var agi = 0;
      while agi < array.len(acr.gids) {
        let agid = __resolve(st, array.at(acr.gids, agi));
        let agn = vec.get(st.nodes, agid);
        if agn.kind == K_UNKNOWN or (agn.kind == K_VAR and agn.poly == 0) {
          bad_inf = 1
        };
        agi = agi + 1
      };
      if bad_inf == 1 and vec.len(st.hard) < 100 {
        vec.push(st.hard, string.format("{}:{}:{}: type mismatch: cannot infer generic type argument",
                                        [acr.mod, acr.line, acr.col]))
      }
    };
    ambi = ambi + 1
  };
  ;; 泛型实例传播闭包：从非泛型调用点得到外层具体实例，再把泛型方法体内
  ;; 嵌套调用的符号类型参数替换成具体类型，补充被调泛型函数的 tg 实例。
  let inst_seen<map<str,int>> = map.new();
  let inst_map<map<str,arr<arr<str>>>> = map.new();
  let all_calls = vec.to_array(st.calls);
  var isc = 0;
  while isc < array.len(all_calls) {
    let icr = array.at(all_calls, isc);
    if icr.caller == "" and array.len(icr.gids) > 0 {
      let inames<vec<str>> = vec.new();
      var iok = 1;
      var isi = 0;
      while isi < array.len(icr.gids) {
        let inm = __type_name(st, array.at(icr.gids, isi), 0);
        if inm == "" { iok = 0 } else { vec.push(inames, inm) };
        isi = isi + 1
      };
      if iok == 1 and vec.len(inames) > 0 {
        let iarr = vec.to_array(inames);
        let iskey = string.format("{}|{}", [icr.key, string.join(iarr, ",")]);
        if map.has(inst_seen, iskey) == 0 {
          map.put(inst_seen, iskey, 1);
          let oldv0 = map.get(inst_map, icr.key);
          let nv0<vec<arr<str>>> = vec.new();
          if oldv0 is not null {
            let oa0 = oldv0;
            var oxi = 0;
            while oxi < array.len(oa0) {
              vec.push(nv0, array.at(oa0, oxi));
              oxi = oxi + 1
            }
          };
          vec.push(nv0, iarr);
          map.put(inst_map, icr.key, vec.to_array(nv0))
        }
      }
    };
    isc = isc + 1
  };
  var pass_changed = 1;
  var pass_count = 0;
  while pass_changed == 1 and pass_count < 24 {
    pass_changed = 0;
    var ipc = 0;
    while ipc < array.len(all_calls) {
      let pcr = array.at(all_calls, ipc);
      if pcr.caller != "" and array.len(pcr.gids) > 0 {
        let onames_v = map.get(__gen_names, pcr.caller);
        let oinst_v = map.get(inst_map, pcr.caller);
        if onames_v is not null and oinst_v is not null {
          let onames = onames_v;
          let oinst = oinst_v;
          let tpl<vec<str>> = vec.new();
          var tok = 1;
          var ti = 0;
          while ti < array.len(pcr.gids) {
            let tnm = __type_name(st, array.at(pcr.gids, ti), 0);
            if tnm == "" { tok = 0 } else { vec.push(tpl, tnm) };
            ti = ti + 1
          };
          if tok == 1 and vec.len(tpl) == array.len(onames) {
            var oi3 = 0;
            while oi3 < array.len(oinst) {
              let otuple = array.at(oinst, oi3);
              if array.len(otuple) == array.len(onames) {
                let cnames<vec<str>> = vec.new();
                var ci3 = 0;
                while ci3 < vec.len(tpl) {
                  let cnm = __subst_tnames(vec.get(tpl, ci3), onames, otuple);
                  vec.push(cnames, cnm);
                  ci3 = ci3 + 1
                };
                let carr = vec.to_array(cnames);
                let cskey = string.format("{}|{}", [pcr.key, string.join(carr, ",")]);
                if map.has(inst_seen, cskey) == 0 {
                  map.put(inst_seen, cskey, 1);
                  pass_changed = 1;
                  let oldv1 = map.get(inst_map, pcr.key);
                  let nv1<vec<arr<str>>> = vec.new();
                  if oldv1 is not null {
                    let oa1 = oldv1;
                    var oxi1 = 0;
                    while oxi1 < array.len(oa1) {
                      vec.push(nv1, array.at(oa1, oxi1));
                      oxi1 = oxi1 + 1
                    }
                  };
                  vec.push(nv1, carr);
                  map.put(inst_map, pcr.key, vec.to_array(nv1));
                  let cgrows<vec<arr<str>>> = vec.new();
                  var cgi = 0;
                  while cgi < array.len(carr) {
                    let cone<arr<str>> = [array.at(carr, cgi)];
                    vec.push(cgrows, cone);
                    cgi = cgi + 1
                  };
                  let tgkey = string.format("tg:{}:p:{}:{}:{}:{}",
                                            [pcr.key, pcr.mod, pcr.line, pcr.col,
                                             string.join(carr, ",")]);
                  map.put(st.auto_types, tgkey, vec.to_array(cgrows))
                }
              };
              oi3 = oi3 + 1
            }
          }
        }
      };
      ipc = ipc + 1
    };
    pass_count = pass_count + 1
  };
  if pass_changed == 1 {
    __hard_plain(st, "type mismatch: generic instantiation does not converge")
  };
  let checks = vec.to_array(st.checks);
  var ci = 0;
  while ci < array.len(checks) {
    let ck = array.at(checks, ci);
    let kk = __kind(st, ck.tid);
    var bad = 0;
    if kk == K_UNKNOWN {
      bad = 1
    } else if kk == K_VAR {
      let cn = vec.get(st.nodes, __resolve(st, ck.tid));
      if cn.poly == 0 { bad = 1 }
    } else if array.len(ck.allowed) > 0 {
      var okk = 0;
      var aj = 0;
      while aj < array.len(ck.allowed) {
        if __kind(st, array.at(ck.allowed, aj)) == kk { okk = 1 };
        aj = aj + 1
      };
      if okk == 0 { bad = 1 }
    };
    if bad == 1 and vec.len(st.hard) < 100 {
      vec.push(st.hard, string.format("{}:{}:{}: unresolved/mismatched type: {}",
                                      [ck.mod, ck.line, ck.col, ck.what]))
    };
    ci = ci + 1
  };
  let pf = vec.to_array(st.pending_fields);
  var pi = 0;
  while pi < array.len(pf) {
    let item = array.at(pf, pi);
    let r = __resolve(st, item.recv);
    let n = vec.get(st.nodes, r);
    if n.kind == K_REC {
      let names = n.ys;
      var fi = 0;
      while fi < array.len(names) {
        if array.at(names, fi) == item.name {
          map.put(st.fmap, string.format("{}:{}:{}",
                                         [item.mod, item.line, item.col]), fi);
          fi = array.len(names)
        } else {
          fi = fi + 1
        }
      }
    };
    pi = pi + 1
  };
  __summary(st)
};

export analyze;
