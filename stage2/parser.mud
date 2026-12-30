;; stage1/parser.mud — 递归下降语法分析（spec/04-interfaces.md §2、§3、§5）
;;
;; parse(tokens, file) -> 模块 AST：
;;     record[ file: "a.mud", statements: [node…] ]
;; 节点是 record，k 字段是种类名（04 §2.1 / §2.2 两张表）。`export` /
;; `c_header` / `c_link` 不进 AST：扫描期已经消费掉（04 §2.2）。
;;
;; format_ast(module_ast) 给 -ast 用：与源码同形的紧凑形式，一条语句一行；
;; 比对前统一压掉空白（04 §5）。stage0 的对应实现是 stage0/parser.py 的
;; format_ast()，S1 要逐字对齐。
;;
;; ── 实现方式：状态记录 + 自由函数 ──────────────────────────────────────
;; stage0 把状态放在 Parser 对象里（self.pos / self.scopes / self.loop_depth…）。
;; nblang 没有类，这里用一个 state record 显式当第一个参数传下去：
;;     record[ tokens, file, pos, scopes, loop_depth, lambda_depth, import_ok ]
;; 好处是每个函数"读了什么、写了什么"一眼可见，不用猜 self 里还藏着什么。
;;
;; ── 三个容易踩的点 ────────────────────────────────────────────────────
;; 1. 作用域栈**只**用来查"同层重复绑定"（00 §5），不查 unbound —— 名字解析
;;    与 unbound 是 lower 的事（01 §3.4 的槽位模型）。所以 -c 能过、默认编译
;;    可能报 `unbound: x`，这不是 bug。
;; 2. `for` 的循环变量与循环体局部名**共用一个块**（09 §5.8 的模板）：
;;    先 push 一层作用域，声明循环变量，然后解析块时**不再** push。`lmb`
;;    的形参与函数体同理。其余块（if/while/裸块）各 push 一层。
;; 3. 整数越界检查（对应 stage0 的 _check_int_literals）：解析期把创建的
;;    Int 节点登记在 st.ints 里，整个模块解析完后按创建（=源码/遍历）顺序
;;    检查 big != 0。解析期允许 Int(2^63) 短暂存在，好让一元减号把它折成
;;    INT_MIN（`-9223372036854775808`）；折叠时把被折掉的旧节点 big 清 0。
;;    这样不需要解析后再对整棵 AST 做一遍反射遍历（省 ~8 ms 自编译）。
;;
;; 依赖：stage1/diag、stage1/lexer、std/core/{array,string,vec,map,record,type}。
;; 没有单独的 ast.mud：节点形状就是 04 §2 的两张表，构造函数与解析器放在一起。

let diag        = import("diag");
let ast = import("ast");
let lexer       = import("lexer");
let array       = import("std/core/array");
let string      = import("std/core/string");
let vec         = import("std/core/vec");
let map         = import("std/core/map");

let __ufcs_names<map<str,int>> = map.new();
let __ufcs_modules<map<str,int>> = map.new();
let __flow_used<map<str,int>> = map.new();
let __extra_stmts<vec<Node>> = vec.new();
let __trait_names<map<str,int>> = map.new();
let __type_names<map<str,int>> = map.new();
var __in_match_subject<int> = 0;
var __next_is_step<int> = 0;

let __looks_like_match_arms = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let start_pos<int>)<int> {
  let toks = st.tokens;
  let n = array.len(toks);
  if start_pos >= n or array.at(toks, start_pos).text != "[" { return 0 };
  var depth = 0;
  var i = start_pos;
  while i < n {
    let t = array.at(toks, i).text;
    if t == "[" or t == "(" or t == "{" { depth = depth + 1 }
    else if t == "]" or t == ")" or t == "}" {
      depth = depth - 1;
      if depth == 0 { return 0 }
    } else if t == ":" and depth == 1 {
      return 1
    };
    i = i + 1
  };
  0
};

let __defer_frames<vec<record[items:vec<Node>, lambda:int, loop:int]>> = vec.new();
let __lambda_rets<vec<str>> = vec.new();
let __type_ret_kind<map<str,str>> = map.new();

;; ═══════════════════════════════════════════════════════════════════════
;; 保留字与角色表
;; ═══════════════════════════════════════════════════════════════════════

;; 00 §1 的关键字 + 07 的四个绑定关键字。任何一级都不许把保留字当
;; 变量名 / 参数名 / 字段名。与 stage0 的 parser.KEYWORDS 是同一张表。
;; 关键字编号（1..24 为保留字；25..29 为仅表达式位置识别的 c_bind_*）。
;;   1 lmb  2 let  3 var  4 return  5 break  6 continue  7 if  8 else
;;   9 while 10 for 11 in 12 match 13 record 14 and 15 or 16 not 17 is
;;   18 null 19 import 20 export 21 c_header 22 c_link
;;   23 c_bind_func 24 c_bind_value 25 c_bind_field 26 c_bind_field_set
;;   27 c_bind_deref 28 c_bind_deref_set 29 c_bind_alloc
let __kw_id = lmb (let name<str>)<int> {
  let c = string.byte_at(name, 0);
  if c == 108 {                      ;; l
    if name == "lmb" { return 1 };
    if name == "let" { return 2 }
  } else if c == 118 {               ;; v
    if name == "var" { return 3 }
  } else if c == 114 {               ;; r
    if name == "return" { return 4 };
    if name == "record" { return 13 }
  } else if c == 98 {                ;; b
    if name == "break" { return 5 }
  } else if c == 99 {                ;; c
    if name == "continue" { return 6 };
    if name == "c_header" { return 21 };
    if name == "c_link" { return 22 };
    if name == "c_bind_func" { return 23 };
    if name == "c_bind_value" { return 24 };
    if name == "c_bind_field" { return 25 };
    if name == "c_bind_field_set" { return 26 };
    if name == "c_bind_deref" { return 27 };
    if name == "c_bind_deref_set" { return 28 };
    if name == "c_bind_alloc" { return 29 }
  } else if c == 105 {               ;; i
    if name == "if" { return 7 };
    if name == "in" { return 11 };
    if name == "is" { return 17 };
    if name == "import" { return 19 }
  } else if c == 101 {               ;; e
    if name == "else" { return 8 };
    if name == "export" { return 20 };
    if name == "enum" { return 30 }
  } else if c == 119 {               ;; w
    if name == "while" { return 9 }
  } else if c == 102 {               ;; f
    if name == "for" { return 10 }
  } else if c == 100 {               ;; d
    if name == "defer" { return 31 }
  } else if c == 109 {               ;; m
    if name == "match" { return 12 }
  } else if c == 97 {                ;; a
    if name == "and" { return 14 }
  } else if c == 111 {               ;; o
    if name == "or" { return 15 }
  } else if c == 110 {               ;; n
    if name == "not" { return 16 };
    if name == "null" { return 18 }
  };
  0
};

let __is_keyword = lmb (let name<str>)<int> {
  let id = __kw_id(name);
  if (id >= 1 and id <= 24) or id == 31 { 1 } else { 0 }
};

;; 07 §2 的参数角色（封闭集合）。
let __is_param_role = lmb (let role<str>)<int> {
  match role [
    "int": 1, "float": 1, "str": 1, "cstr": 1, "value": 1,
    "handle": 1, "out_bytes": 1, "out_buf": 1, "int_ptr": 1,
    "float_ptr": 1, "rest": 1,
    _: 0,
  ]
};

;; 07 §3 的返回角色（"handle!" 单独表示，见 __parse_return_role）。
let __is_return_role = lmb (let role<str>)<int> {
  match role [
    "value": 1, "int": 1, "float": 1, "str": 1, "handle": 1,
    "handle!": 1, "status": 1, "bytes": 1, "none": 1,
    _: 0,
  ]
};

;; c_bind_field 的读角色（07 §8）：标量 int/float，指针 handle，char[N] str。
let __is_field_role = lmb (let role<str>)<int> {
  match role [
    "int": 1, "float": 1, "handle": 1, "str": 1,
    _: 0,
  ]
};

;; 写字段 / 写解引用目标只收标量（07 §8.2）。
let __is_scalar_role = lmb (let role<str>)<int> {
  if role == "int" { return 1 };
  if role == "float" { return 1 };
  0
};

;; 字符分类（给标识符 / C 名字校验用）。只看 ASCII：非 ASCII 在 nblang 里
;; 不是合法标识符（00 §1），lexer 也不会把它切成 IDENT。
let __is_ascii_alpha = lmb (let c<int>)<int> {
  (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
};
let __is_ascii_digit = lmb (let c<int>)<int> { c >= 48 and c <= 57 };
let __is_ascii_alnum = lmb (let c<int>)<int> {
  __is_ascii_alpha(c) or __is_ascii_digit(c)
};

;; 整个字符串都是 ASCII？（stage0 的 text.isascii()）
let __is_ascii = lmb (let text<str>)<int> {
  var i = 0;
  var ok = 1;
  while i < array.len(text) and ok == 1 {
    if array.at(text, i) > 127 { ok = 0 };
    i = i + 1
  };
  ok
};

;; 字符在不在允许集合里：只接受 ASCII 字母/数字/`_`（+ 可选空格）。
;; used_space=1 时再接受空格（C 类型名允许 `unsigned int`）。
let __is_c_name = lmb (let text<str>, let allow_space<int>)<int> {
  if array.len(text) == 0 { return 0 };
  let first = array.at(text, 0);
  if __is_ascii_alpha(first) == 0 and first != 95 { return 0 };
  var i = 0;
  while i < array.len(text) {
    let c = array.at(text, i);
    let ok = __is_ascii_alnum(c) or c == 95 or (allow_space == 1 and c == 32);
    if ok == 0 { return 0 };
    i = i + 1
  };
  1
};

;; ═══════════════════════════════════════════════════════════════════════
;; 节点构造函数
;; ═══════════════════════════════════════════════════════════════════════
;; stage0 的 _mk(cls, tok, **kwargs) 等价物：位置从 token 取，其余字段显式传。
;; nblang 的 record 字段集在构造时固定，所以每种节点一个构造函数；字段顺序
;; 与 stage0 dataclass 的声明顺序一致（泛型遍历的递归顺序因此也一致）。
;; 节点不带 file：一个模块的所有 token 共享同一个显示名，函数里用 st.file。

let __int = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let value<int>, let big<int>)<record[k:int, line:int, col:int, val:int, big:int]> {
  record[ k: ast.K_INT, line: tok.line, col: tok.col, val: value, big: big ]
};
let __float = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let value<float>)<Node> {
  record[ k: ast.K_FLOAT, line: tok.line, col: tok.col, val: value ]
};
let __str = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let value<str>)<Node> {
  record[ k: ast.K_STR, line: tok.line, col: tok.col, val: value ]
};
let __null = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<Node> {
  record[ k: ast.K_NULL, line: tok.line, col: tok.col ]
};
let __sym = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let name<str>)<Node> {
  record[ k: ast.K_SYM, line: tok.line, col: tok.col, name: name ]
};
let __wild = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<Node> {
  record[ k: ast.K_WILD, line: tok.line, col: tok.col ]
};
let __call = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let callee<Node>,  let args<arr<Node>>,  let type_args<arr<NodeType>>)<Node> {
  record[ k: ast.K_CALL, line: tok.line, col: tok.col,
          callee: callee, args: args, type_args: type_args ]
};
let __index_node = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let recv<Node>,  let index<Node>)<Node> {
  record[ k: ast.K_INDEX, line: tok.line, col: tok.col,
          recv: recv, index: index ]
};
let __field_node = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let recv<Node>,  let name<str>)<Node> {
  record[ k: ast.K_FIELD, line: tok.line, col: tok.col,
          recv: recv, name: name ]
};
let __unary = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let op<str>,  let x<Node>)<Node> {
  record[ k: ast.K_UNARY, line: tok.line, col: tok.col, op: op, x: x ]
};
let __binary = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let op<str>,  let l<Node>,  let r<Node>)<Node> {
  record[ k: ast.K_BINARY, line: tok.line, col: tok.col, op: op, l: l, r: r ]
};
let __logical = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let op<str>,  let l<Node>,  let r<Node>)<Node> {
  record[ k: ast.K_LOGICAL, line: tok.line, col: tok.col, op: op, l: l, r: r ]
};
let __compare = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let op<str>,  let l<Node>,  let r<Node>)<Node> {
  record[ k: ast.K_COMPARE, line: tok.line, col: tok.col, op: op, l: l, r: r ]
};
let __block = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let body<arr<Node>>)<record[k:int, line:int, col:int, body:arr<Node>]> {
  record[ k: ast.K_BLOCK, line: tok.line, col: tok.col, body: body ]
};
let __if = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let cond<Node>,  let then<record[k:int, line:int, col:int, body:arr<Node>]>,  let els<Node?>)<Node> {
  record[ k: ast.K_IF, line: tok.line, col: tok.col,
          cond: cond, then: then, els: els ]
};
let __while = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let cond<Node>,  let body<record[k:int, line:int, col:int, body:arr<Node>]>)<Node> {
  record[ k: ast.K_WHILE, line: tok.line, col: tok.col, cond: cond, body: body ]
};
let __for = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let mode<str>,  let name<str>,  let iter<Node>,  let body<record[k:int, line:int, col:int, body:arr<Node>]>,  let types<arr<NodeType>?>)<Node> {
  record[ k: ast.K_FOR, line: tok.line, col: tok.col,
          mode: mode, name: name, iter: iter, body: body, types: types ]
};
;; Arm 在 stage0 里没有位置（不是 Node 子类），这里也不带 line/col。
let __arm = lmb (let pattern<Node>,  let guard<Node?>,  let body<Node>)<record[k:int, pattern:Node, guard:Node?, body:Node]> {
  record[ k: ast.K_ARM, pattern: pattern, guard: guard, body: body ]
};
let __match = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let subject<Node>,  let arms<arr<record[k:int, pattern:Node, guard:Node?, body:Node]>>)<Node> {
  record[ k: ast.K_MATCH, line: tok.line, col: tok.col,
          subject: subject, arms: arms ]
};
;; v4 类型节点：Type = record[ k:"Type", name, args, fields, nullable ]。
;; fields 只用于 record[...]：数组元素是 record[ name, type ]。
let __type_node = lmb (let name<str>,  let args<arr<NodeType>>,  let fields<arr<record[name:str, type:NodeType]>>,  let nullable<int>)<NodeType> {
  record[ k: ast.K_TYPE, name: name, args: args, fields: fields,
          nullable: nullable ]
};
let __type_simple = lmb (let name<str>)<NodeType> {
  __type_node(name, [], [], 0)
};

;; Param / RecField 带位置但不带 k：它们只作为字段元素出现，不是独立语句。
;; types 为 null 表示没有标注；否则是类型数组（有限类型集合，单类型长度 1）。
let __param = lmb (let mode<str>,  let name<str>,  let line<int>,  let col<int>,  let types<arr<NodeType>?>)<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]> {
  record[ mode: mode, name: name, line: line, col: col, types: types ]
};
let __lambda = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let params<arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>>,  let body<record[k:int, line:int, col:int, body:arr<Node>]>,  let has_lmb<int>,  let ret_types<arr<NodeType>?>,  let generics<arr<str>>,  let generic_bounds<arr<arr<NodeType>>>)<Node> {
  record[ k: ast.K_LAMBDA, line: tok.line, col: tok.col,
          params: params, body: body, has_lmb: has_lmb,
          ret_types: ret_types, generics: generics,
          generic_bounds: generic_bounds ]
};
;; v4 显式类型转换节点：value<Type>。
let __cast = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let value<Node>,  let target<NodeType>)<Node> {
  record[ k: ast.K_CAST, line: tok.line, col: tok.col,
          value: value, type: target ]
};
let __recfield = lmb (let name<str>,  let value<Node>,  let line<int>,  let col<int>)<record[name:str, value:Node, line:int, col:int]> {
  record[ name: name, value: value, line: line, col: col ]
};
let __record = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let fields<arr<record[name:str, value:Node, line:int, col:int]>>)<Node> {
  record[ k: ast.K_RECORD, line: tok.line, col: tok.col, fields: fields ]
};
let __array = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let elements<arr<Node>>)<Node> {
  record[ k: ast.K_ARRAY, line: tok.line, col: tok.col, elements: elements ]
};
let __bind_func = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let symbol<str>, let params<arr<str>>, let ret<str>)<Node> {
  record[ k: ast.K_BIND_FUNC, line: tok.line, col: tok.col,
          symbol: symbol, params: params, ret: ret ]
};
let __bind_value = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let symbol<str>, let ret<str>)<Node> {
  record[ k: ast.K_BIND_VALUE, line: tok.line, col: tok.col,
          symbol: symbol, ret: ret ]
};
let __bind_field = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let ctype<str>, let field<str>, let role<str>)<Node> {
  record[ k: ast.K_BIND_FIELD, line: tok.line, col: tok.col,
          ctype: ctype, field: field, role: role ]
};
let __bind_field_set = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let ctype<str>, let field<str>, let role<str>)<Node> {
  record[ k: ast.K_BIND_FIELD_SET, line: tok.line, col: tok.col,
          ctype: ctype, field: field, role: role ]
};
let __bind_deref = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let ctype<str>, let role<str>)<Node> {
  record[ k: ast.K_BIND_DEREF, line: tok.line, col: tok.col,
          ctype: ctype, role: role ]
};
let __bind_deref_set = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let ctype<str>, let role<str>)<Node> {
  record[ k: ast.K_BIND_DEREF_SET, line: tok.line, col: tok.col,
          ctype: ctype, role: role ]
};
let __bind_alloc = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let ctype<str>)<Node> {
  record[ k: ast.K_BIND_ALLOC, line: tok.line, col: tok.col, ctype: ctype ]
};
let __import_node = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let module<str>)<Node> {
  record[ k: ast.K_IMPORT, line: tok.line, col: tok.col, module: module ]
};
;; ── 语句 ──
let __let = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let name<str>,  let value<Node>,  let types<arr<NodeType>?>)<Node> {
  record[ k: ast.K_LET, line: tok.line, col: tok.col, name: name,
          value: value, types: types ]
};
let __var = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let name<str>,  let value<Node>,  let types<arr<NodeType>?>)<Node> {
  record[ k: ast.K_VAR, line: tok.line, col: tok.col, name: name,
          value: value, types: types ]
};
let __assign = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let target<Node>,  let value<Node>)<Node> {
  record[ k: ast.K_ASSIGN, line: tok.line, col: tok.col,
          target: target, value: value ]
};
let __return = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let value<Node?>)<Node> {
  record[ k: ast.K_RETURN, line: tok.line, col: tok.col, value: value ]
};
let __break = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<Node> {
  record[ k: ast.K_BREAK, line: tok.line, col: tok.col ]
};
let __continue = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<Node> {
  record[ k: ast.K_CONTINUE, line: tok.line, col: tok.col ]
};
let __expr_stmt = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let expr<Node>,  let semi<int>)<Node> {
  record[ k: ast.K_EXPR_STMT, line: tok.line, col: tok.col,
          expr: expr, semi: semi ]
};

;; ═══════════════════════════════════════════════════════════════════════
;; 状态记录与 token 操作
;; ═══════════════════════════════════════════════════════════════════════

;; 解析一个模块的全部状态。所有 __parse_* 函数都收它当第一个参数。
;;   pos          下一个待读 token 的下标
;;   scopes       作用域栈：vec，每项是一张 map（名字 -> 1）
;;   loop_depth   >0 才允许 break/continue
;;   lambda_depth >0 才允许 return
;;   import_ok    当前表达式是否在"顶层 let 的整个右侧"位置
let __state = lmb (let tokens<arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>>, let file<str>)<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]> {
  record[ tokens: tokens, file: file, pos: 0,
          scopes: vec.new(), loop_depth: 0, lambda_depth: 0,
          import_ok: 0, depth: 0, ints: vec.new(), lmb_seen: 0 ]
};

;; 看第 offset 个 token。越界返回最后一个（永远是 EOF）——stage0 的 _peek
;; 同样这么兜底，这样调用方不用到处判越界。
let __peek = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let offset<int>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let n = array.len(st.tokens);
  let i = st.pos + offset;
  if i >= n {
    array.at(st.tokens, n - 1)
  } else {
    array.at(st.tokens, i)
  }
};

;; 前进一个 token；EOF 不再前进（否则会越界）。
let __advance = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let tok = __peek(st, 0);
  if tok.kind != lexer.TK_EOF { st.pos = st.pos + 1 };
  tok
};

;; tok 的文本是否等于 text。写成"不是符号就一律不等"，避免把 STR/INT 的
;; 内容当符号比较（stage0 的 _at_text 还要求 kind 在 IDENT/OP/PUNCT 里）。
let __text_is = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let text<str>)<int> {
  let kind = tok.kind;
  if kind == lexer.TK_IDENT or kind == lexer.TK_OP or kind == lexer.TK_PUNCT {
    if tok.text == text { 1 } else { 0 }
  } else {
    0
  }
};

let __at_text = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let text<str>)<int> {
  __text_is(__peek(st, 0), text)
};

let __at_text_at = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let offset<int>, let text<str>)<int> {
  __text_is(__peek(st, offset), text)
};

;; 当前 token 是不是关键字 text（只认 IDENT，`"if"` 这种字符串字面量不算）。
let __at_keyword = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let text<str>)<int> {
  let tok = __peek(st, 0);
  if tok.kind == lexer.TK_IDENT and tok.text == text { 1 } else { 0 }
};

;; 吃一个符号；不是就给 null（不是报错）。
let __eat_text = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let text<str>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]?> {
  if __at_text(st, text) == 1 { return __advance(st) };
  null
};

;; 错误消息里怎么称呼一个 token（stage0 的 _describe）。
let __describe = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<str> {
  if tok.kind == lexer.TK_EOF { return "end of file" };
  if tok.kind == lexer.TK_STR { return "string literal" };
  string.format("'{}'", [tok.text])
};

;; 嵌套深度上限：递归下降每层括号/块都吃栈帧，真放开了只会把 C 栈打穿
;; （进程直接 SIGSEGV，没有诊断）。200 层远超真实代码，超了报编译错误。
;;
;; stage0（Python）用同一常量：那边兜底在 RecursionError，这里兜底在深度计数，
;; 所以两边的**诊断文本与位置一致**（含退 1，不是崩溃）。
let __nesting_limit = 200;

let __enter_nesting = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<null> {
  st.depth = st.depth + 1;
  if st.depth > __nesting_limit {
    __error(st, "nesting too deep")
  }
};

let __leave_nesting = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<null> {
  st.depth = st.depth - 1
};

;; 报错即中止（01 §9 失败即中止）：diag.error_at 打印后退出 1，
;; 所以调用点后面不用再写"返回/中止"的控制流。
let __error = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let msg<str>)<null> {
  let tok = __peek(st, 0);
  diag.error_at(st.file, tok.line, tok.col, msg)
};

let __error_at = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let msg<str>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<null> {
  diag.error_at(st.file, tok.line, tok.col, msg)
};

;; 必须是 text（默认消息 `expected '<text>'`）。
let __expect_text = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let text<str>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let tok = __peek(st, 0);
  if tok.kind == lexer.TK_EOF or tok.text != text {
    __error(st, string.format("expected '{}', got {}",
                              [text, __describe(tok)]))
  };
  __advance(st)
};

;; 与上一个相同，但错误消息里的"期望"用调用方给的整句（含引号）。
;; 例如 `expected ';' after binding, got 'y'`。
let __expect_text_as = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let text<str>, let what<str>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let tok = __peek(st, 0);
  if tok.kind == lexer.TK_EOF or tok.text != text {
    __error(st, string.format("expected {}, got {}",
                              [what, __describe(tok)]))
  };
  __advance(st)
};

let __expect_kind = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let kind<int>, let what<str>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let tok = __peek(st, 0);
  if tok.kind != kind {
    __error(st, string.format("expected {}, got {}",
                              [what, __describe(tok)]))
  };
  __advance(st)
};

;; 吃一个合法名字，返回它的 token（名字就是 tok.text）。
;; 拒绝：非 IDENT、保留字、`_`、非 ASCII（stage0 的 _expect_name）。
let __expect_name = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let what<str>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let tok = __peek(st, 0);
  if tok.kind != lexer.TK_IDENT {
    __error(st, string.format("expected {}, got {}",
                              [what, __describe(tok)]))
  };
  let text = tok.text;
  if __is_keyword(text) == 1 {
    __error_at(st, string.format("reserved keyword '{}' cannot be used as {}",
                                 [text, what]), tok)
  };
  if text == "_" {
    __error_at(st, "'_' is only a wildcard pattern, not a name", tok)
  };
  if __is_ascii(text) == 0 {
    __error_at(st, "identifier must be ascii", tok)
  };
  __advance(st)
};

;; 与 __expect_name 相同，但允许丢弃绑定 `_`（用于 let/for/lmb 参数位置）。
let __expect_binding_name = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let what<str>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  let tok = __peek(st, 0);
  if tok.kind != lexer.TK_IDENT {
    __error(st, string.format("expected {}, got {}",
                              [what, __describe(tok)]))
  };
  let text = tok.text;
  if __is_keyword(text) == 1 {
    __error_at(st, string.format("reserved keyword '{}' cannot be used as {}",
                                 [text, what]), tok)
  };
  if __is_ascii(text) == 0 {
    __error_at(st, "identifier must be ascii", tok)
  };
  __advance(st)
};

;; ═══════════════════════════════════════════════════════════════════════
;; 作用域（只管重复绑定，不管 unbound）
;; ═══════════════════════════════════════════════════════════════════════

let __push_scope = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<null> {
  vec.push(st.scopes, map.new())
};

let __pop_scope = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<null> {
  vec.pop(st.scopes);
  null
};

;; 当前（最内层）作用域。
let __current_scope = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<map<str,int>> {
  vec.get(st.scopes, vec.len(st.scopes) - 1)
};

let __is_bound = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let name<str>)<int> {
  var si = vec.len(st.scopes) - 1;
  while si >= 0 {
    if map.has(vec.get(st.scopes, si), name) == 1 { return 1 };
    si = si - 1
  };
  0
};

;; 在当前作用域声明 name；同层重复是编译错误（00 §5）。
;; 位置用调用方给的 line/col —— 参数与 record 字段没有"名字 token"可传
;; （stage0 为此专门造了 _FakeTok）。
let __declare = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let name<str>, let line<int>, let col<int>)<null> {
  let scope = __current_scope(st);
  if map.has(scope, name) == 1 {
    diag.error_at(st.file, line, col,
                  string.format("duplicate binding: {}", [name]))
  };
  map.put(scope, name, 1)
};

;; ═══════════════════════════════════════════════════════════════════════
;; v4 类型语法（后缀 <...> / 类型集合）
;; ═══════════════════════════════════════════════════════════════════════

let __is_type_builtin = lmb (let name<str>)<int> {
  if name == "int" or name == "uint"
     or name == "i8" or name == "i16" or name == "i32" or name == "i64" or name == "isize"
     or name == "u8" or name == "u16" or name == "u32" or name == "u64" or name == "usize"
     or name == "float" or name == "f32" or name == "f64"
     or name == "bool" or name == "char"
     or name == "str" or name == "null" or name == "handle" { return 1 };
  0
};

let __scan_cursor = lmb (let tokens<arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>>, let pos<int>)<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]> {
  record[ tokens: tokens, pos: pos, half: 0 ]
};

let __cur_tok = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>)<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  array.at(c.tokens, c.pos)
};

let __cur_text = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>)<str> {
  if c.half == 1 { ">" } else {
    let t = array.at(c.tokens, c.pos).text;
    if t == ">>" { ">" } else { t }
  }
};

let __cur_kind = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>)<int> {
  if c.half == 1 { return lexer.TK_OP };
  array.at(c.tokens, c.pos).kind
};

let __cur_advance = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>)<null> {
  let tok = array.at(c.tokens, c.pos);
  if c.half == 1 {
    c.half = 0;
    c.pos = c.pos + 1
  } else if tok.text == ">>" {
    c.half = 1
  } else {
    c.pos = c.pos + 1
  }
};

let __scan_expect = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>, let text<str>)<int> {
  if __cur_text(c) != text { return 0 };
  __cur_advance(c);
  1
};

;; 返回 1 成功，0 失败；c 停在类型之后。支持嵌套 >> 拆分。
let __scan_type = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>)<int> {
  if __cur_kind(c) != lexer.TK_IDENT { return 0 };
  let name = __cur_text(c);
  __cur_advance(c);
  if __is_type_builtin(name) == 1 {
    ;; scalar
  } else if name == "arr" or name == "vec" or name == "wire" or name == "Option" {
    if __scan_expect(c, "<") == 0 { return 0 };
    if __scan_type(c) == 0 { return 0 };
    if __scan_expect(c, ">") == 0 { return 0 }
  } else if name == "map" {
    if __scan_expect(c, "<") == 0 { return 0 };
    if __scan_type(c) == 0 { return 0 };
    if __scan_expect(c, ",") == 0 { return 0 };
    if __scan_type(c) == 0 { return 0 };
    if __scan_expect(c, ">") == 0 { return 0 }
  } else if name == "fn" {
    if __cur_text(c) == "<" {
      if __scan_expect(c, "<") == 0 { return 0 };
      if __cur_kind(c) != lexer.TK_IDENT { return 0 };
      __cur_advance(c);
      while __cur_text(c) == "," {
        __cur_advance(c);
        if __cur_kind(c) != lexer.TK_IDENT { return 0 };
        __cur_advance(c)
      };
      if __scan_expect(c, ">") == 0 { return 0 }
    };
    if __scan_expect(c, "(") == 0 { return 0 };
    if __cur_text(c) != ")" {
      if __scan_type(c) == 0 { return 0 };
      while __cur_text(c) == "," {
        __cur_advance(c);
        if __scan_type(c) == 0 { return 0 }
      }
    };
    if __scan_expect(c, ")") == 0 { return 0 };
    if __scan_expect(c, "<") == 0 { return 0 };
    if __scan_type(c) == 0 { return 0 };
    if __scan_expect(c, ">") == 0 { return 0 }
  } else if name == "record" {
    if __scan_expect(c, "[") == 0 { return 0 };
    if __cur_text(c) != "]" {
      if __cur_kind(c) != lexer.TK_IDENT { return 0 };
      __cur_advance(c);
      if __scan_expect(c, ":") == 0 { return 0 };
      if __scan_type(c) == 0 { return 0 };
      while __cur_text(c) == "," {
        __cur_advance(c);
        if __cur_kind(c) != lexer.TK_IDENT { return 0 };
        __cur_advance(c);
        if __scan_expect(c, ":") == 0 { return 0 };
        if __scan_type(c) == 0 { return 0 }
      }
    };
    if __scan_expect(c, "]") == 0 { return 0 }
  } else if (string.byte_at(name, 0) >= 65 and string.byte_at(name, 0) <= 90) or map.has(__type_names, name) == 1 {
    ;; 泛型类型变量/命名类型；命名类型可带 <T1,...> 实参。
    if __cur_text(c) == "<" {
      if __scan_expect(c, "<") == 0 { return 0 };
      if __scan_type(c) == 0 { return 0 };
      while __cur_text(c) == "," {
        __cur_advance(c);
        if __scan_type(c) == 0 { return 0 }
      };
      if __scan_expect(c, ">") == 0 { return 0 }
    }
  } else {
    return 0
  };

  if __cur_text(c) == "?" { __cur_advance(c) };
  if __cur_text(c) == "!" {
    __cur_advance(c);
    if __scan_type(c) == 0 { return 0 }
  };
  1
};

let __scan_type_list = lmb (let c<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, pos:int, half:int]>)<int> {
  if __scan_expect(c, "<") == 0 { return 0 };
  if __scan_type(c) == 0 { return 0 };
  while __cur_text(c) == "," {
    __cur_advance(c);
    if __scan_type(c) == 0 { return 0 }
  };
  if __scan_expect(c, ">") == 0 { return 0 };
  1
};

let __looks_like_typeset = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let c = __scan_cursor(st.tokens, st.pos);
  __scan_type_list(c)
};

let __looks_like_cast = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  if __looks_like_typeset(st) == 0 { return 0 };
  let c = __scan_cursor(st.tokens, st.pos);
  if __scan_expect(c, "<") == 0 { return 0 };
  if __scan_type(c) == 0 { return 0 };
  __scan_expect(c, ">")
};

let __eat_gt = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let tok = __peek(st, 0);
  if tok.text == ">" {
    __advance(st);
    return 1
  };
  if tok.text == ">>" {
    ;; 一个 >> token 拆成两个 >：吃掉前半，留下后半给外层。
    tok.text = ">";
    return 1
  };
  0
};

let __expect_gt = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<null> {
  if __eat_gt(st) == 0 {
    __expect_text(st, ">")
  };
  null
};

let __parse_type = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<NodeType> {
  let tok = __peek(st, 0);
  if tok.kind != lexer.TK_IDENT {
    __error(st, "expected a type")
  };
  let name = tok.text;
  __advance(st);
  var args = [];
  var fields = [];
  if __is_type_builtin(name) == 1 {
    args = [];
    fields = []
  } else if name == "arr" or name == "vec" or name == "wire" or name == "Option" {
    __expect_text_as(st, "<", string.format("'<' after {}", [name]));
    let t = __parse_type(st);
    __expect_gt(st);
    args = [t]
  } else if name == "map" {
    __expect_text_as(st, "<", "'<' after map");
    let k = __parse_type(st);
    __expect_text(st, ",");
    let v = __parse_type(st);
    __expect_gt(st);
    args = [k, v]
  } else if name == "fn" {
    if __at_text(st, "<") == 1 {
      let gtok = __peek(st, 0);
      __parse_generic_params(st);
      __error_at(st, "polymorphic 'fn<T>(...)<R>' type annotations are not supported yet", gtok)
    };
    __expect_text_as(st, "(", "'(' after fn");
    let ps = vec.new();
    if __eat_text(st, ")") is null {
      var done = 0;
      while done == 0 {
        vec.push(ps, __parse_type(st));
        let comma = __eat_text(st, ",");
        if comma is null {
          __expect_text_as(st, ")", "')' or ','");
          done = 1
        }
      }
    };
    __expect_text_as(st, "<", "'<' for return type in fn(...)<R>");
    let ret = __parse_type(st);
    __expect_gt(st);
    vec.push(ps, ret);
    args = vec.to_array(ps)
  } else if name == "record" {
    __expect_text_as(st, "[", "'[' after record type");
    let fs = vec.new();
    if __eat_text(st, "]") is null {
      var done = 0;
      while done == 0 {
        let fname_tok = __expect_name(st, "a record field name");
        __expect_text_as(st, ":", "':' after field name");
        let ft = __parse_type(st);
        vec.push(fs, record[ name: fname_tok.text, type: ft ]);
        let comma = __eat_text(st, ",");
        if comma is null {
          __expect_text_as(st, "]", "']' or ','");
          done = 1
        }
      }
    };
    fields = vec.to_array(fs)
  } else if name == "type" or name == "trait" or name == "impl" {
    __error_at(st, string.format("'{}' is a declaration meta-annotation and cannot be used as a runtime type", [name]), tok)
  } else if (string.byte_at(name, 0) >= 65 and string.byte_at(name, 0) <= 90) or map.has(__type_names, name) == 1 {
    args = [];
    fields = [];
    if __at_text(st, "<") == 1 {
      args = __parse_typeset(st)
    }
  } else {
    __error_at(st, string.format("expected a type, got '{}'", [name]), tok)
  };
  var nullable = 0;
  if __at_text(st, "?") == 1 {
    __advance(st);
    nullable = 1;
    if name == "int" or name == "float" or name == "null" {
      __error_at(st, "only reference types can be nullable", tok)
    }
  };
  let base_tn = __type_node(name, args, fields, nullable);
  if __at_text(st, "!") == 1 {
    __advance(st);
    let err_tn = __parse_type(st);
    return __type_node("Result", [base_tn, err_tn], [], 0)
  };
  base_tn
};

;; <T1, T2, ...>；返回类型数组。
let __parse_typeset = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<arr<NodeType>> {
  __expect_text_as(st, "<", "'<' before type annotation");
  let ts = vec.new();
  vec.push(ts, __parse_type(st));
  while __at_text(st, ",") == 1 {
    __advance(st);
    vec.push(ts, __parse_type(st))
  };
  __expect_gt(st);
  vec.to_array(ts)
};

let __parse_optional_typeset = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<arr<NodeType>?> {
  if __at_text(st, "<") == 1 {
    return __parse_typeset(st)
  };
  null
};

;; ═══════════════════════════════════════════════════════════════════════
;; 表达式：优先级链
;; ═══════════════════════════════════════════════════════════════════════
;; 00 §2 的 11 级（高 -> 低）：
;;   1 一元 - ~   2 * / %   3 + -   4 << >>   5 &   6 ^   7 |
;;   8 比较（< <= > >= == != in "not in" is "is not"）
;;   9 not        10 and     11 or
;; 注意 `not` 比一元 `-` **低**、比比较**低**、比 and 高（Python 语义，v3.32
;; 收口），所以 `not 1 == 2` 读作 `not (1 == 2)`。

;; 6 个"同形"的左结合二元层共用一个循环：每层只差子层函数与运算符集合。
;; 这样加一个运算符只改一行；也避免把同一段 while 抄六遍抄出笔误。
let __parse_binary_level = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let sub<fn(record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int])<Node>>, let ops<arr<str>>)<Node> {
  var left = sub(st);
  var looping = 1;
  while looping == 1 {
    let tok = __peek(st, 0);
    var matched = 0;
    if tok.kind == lexer.TK_OP {
      var i = 0;
      while i < array.len(ops) and matched == 0 {
        if array.at(ops, i) == tok.text { matched = 1 };
        i = i + 1
      }
    };
    if matched == 0 {
      looping = 0
    } else {
      __advance(st);
      left = __binary(tok, tok.text, left, sub(st))
    }
  };
  left
};

;; 比较层的运算符集合，给 __parse_comparison 与"链式比较"检查共用。
let __is_cmp_op = lmb (let text<str>)<int> {
  match text [
    "<": 1, "<=": 1, ">": 1, ">=": 1, "==": 1, "!=": 1,
    _: 0,
  ]
};

let __parse_or = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  var left = __parse_and(st);
  while __at_keyword(st, "or") == 1 {
    let tok = __advance(st);
    left = __logical(tok, "or", left, __parse_and(st))
  };
  left
};

let __parse_and = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  var left = __parse_not(st);
  while __at_keyword(st, "and") == 1 {
    let tok = __advance(st);
    left = __logical(tok, "and", left, __parse_not(st))
  };
  left
};

let __parse_not = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  if __at_keyword(st, "not") == 1 {
    let tok = __advance(st);
    return __unary(tok, "not", __parse_not(st))
  };
  __parse_comparison(st)
};

let __parse_comparison = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let left = __parse_bitor(st);
  var op = "";
  let tok = __peek(st, 0);
  if tok.kind == lexer.TK_OP and __is_cmp_op(tok.text) == 1
     and (tok.text != "<" or __peek(st, 1).text != "|") {
    op = tok.text;
    __advance(st)
  } else if tok.kind == lexer.TK_IDENT and tok.text == "in" {
    op = "in";
    __advance(st)
  } else if tok.kind == lexer.TK_IDENT and tok.text == "is" {
    op = "is";
    __advance(st);
    if __at_keyword(st, "not") == 1 {
      __advance(st);
      op = "is not"
    }
  } else if tok.kind == lexer.TK_IDENT and tok.text == "not"
            and __at_text_at(st, 1, "in") == 1 {
    ;; `x not in xs`：两个词合成一个运算符。
    __advance(st);
    __advance(st);
    op = "not in"
  };
  if op == "" { return left };

  let right = __parse_bitor(st);
  let node = __compare(tok, op, left, right);

  ;; 没有链式比较：`a < b < c` 是错误，写 `a < b and b < c`（00 §2）。
  let nxt = __peek(st, 0);
  var chained = 0;
  if nxt.kind == lexer.TK_OP and __is_cmp_op(nxt.text) == 1 { chained = 1 };
  if nxt.kind == lexer.TK_IDENT {
    if nxt.text == "in" or nxt.text == "is" or nxt.text == "not" {
      chained = 1
    }
  };
  if chained == 1 {
    __error_at(st, "chained comparison is not allowed; write it with 'and'",
               nxt)
  };
  node
};

let __parse_bitor = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  var left = __parse_bitxor(st);
  while __at_text(st, "|") == 1 and __peek(st, 1).text != ">" {
    let tok = __advance(st);
    left = __binary(tok, "|", left, __parse_bitxor(st))
  };
  left
};

;; 管道 `x |> f` => `f(x)`；`x |> f(a)` => `f(x, a)`；`x |> f(a, -)` => `f(a, x)`（低优先级、左结合）。
var __pipe_rhs_depth<int> = 0;

;; 静态纯工作流内联：`x |> flow<Ctx>[ f, g ]`（无 on:/if/...spread）
;; 直接折叠为 `g(f(x))`，消除 PureFlow record / vec / 包装闭包分配。
let __try_inline_pure_flow = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let right<Node>, let left<Node>)<Node?> {
  if right.k != ast.K_BLOCK { return null };
  let stmts = right.body;
  let sn = array.len(stmts);
  if sn < 2 { return null };
  let s0 = array.at(stmts, 0);
  if s0.k != ast.K_VAR { return null };
  let wfn = s0.name;
  if string.find(wfn, "__wf_", 0) != 0 { return null };
  let v0 = s0.value;
  if v0.k != ast.K_CALL { return null };
  let c0 = v0.callee;
  if c0.k != ast.K_FIELD { return null };
  let r0 = c0.recv;
  if r0.k != ast.K_SYM { return null };
  if r0.name != "__nb_flow" or c0.name != "pure_new" { return null };
  let slast = array.at(stmts, sn - 1);
  if slast.k != ast.K_EXPR_STMT { return null };
  let el = slast.expr;
  if el.k != ast.K_SYM { return null };
  if el.name != wfn { return null };
  let fns<vec<Node>> = vec.new();
  var si = 1;
  while si < sn - 1 {
    let sm = array.at(stmts, si);
    if sm.k != ast.K_EXPR_STMT { return null };
    let em = sm.expr;
    if em.k != ast.K_CALL { return null };
    let cm = em.callee;
    if cm.k != ast.K_FIELD { return null };
    let rm = cm.recv;
    if rm.k != ast.K_SYM { return null };
    if rm.name != "__nb_flow" or cm.name != "pure_step" { return null };
    if array.len(em.args) != 3 { return null };
    vec.push(fns, array.at(em.args, 2));
    si = si + 1
  };
  var cur = left;
  var fi = 0;
  while fi < vec.len(fns) {
    cur = __call(tok, vec.get(fns, fi), [cur], []);
    fi = fi + 1
  };
  cur
};

let __parse_coalesce = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let left = __parse_or(st);
  if __peek(st, 0).text == "??" {
    let tok = __advance(st);
    var right<Node> = __null(tok);
    if __peek(st, 0).kind == lexer.TK_IDENT and __peek(st, 0).text == "return" {
      let rtok = __advance(st);
      if st.lambda_depth <= 0 {
        __error_at(st, "return outside function", rtok)
      };
      right = __return(rtok, __parse_return_value(st))
    } else {
      right = __parse_coalesce(st)
    };
    return __binary(tok, "??", left, right)
  };
  left
};

let __parse_pipe = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  var left = __parse_coalesce(st);
  while __peek(st, 0).text == "|" and __peek(st, 1).text == ">" {
    let tok = __peek(st, 0);
    __advance(st);
    __advance(st);
    let prev_pipe = __pipe_rhs_depth;
    __pipe_rhs_depth = 1;
    let right = __parse_coalesce(st);
    __pipe_rhs_depth = prev_pipe;
    if right.k == ast.K_CALL {
      let rc = right;
      var ph_count = 0;
      var pi = 0;
      while pi < array.len(rc.args) {
        let pa = array.at(rc.args, pi);
        if pa.k == ast.K_SYM {
          if pa.name == "__pipe_ph__" { ph_count = ph_count + 1 }
        };
        pi = pi + 1
      };
      if ph_count == 0 {
        let all<vec<Node>> = vec.new();
        vec.push(all, left);
        var ai = 0;
        while ai < array.len(rc.args) {
          vec.push(all, array.at(rc.args, ai));
          ai = ai + 1
        };
        left = __call(tok, rc.callee, vec.to_array(all), rc.type_args)
      } else if ph_count == 1 {
        let all<vec<Node>> = vec.new();
        var ai = 0;
        while ai < array.len(rc.args) {
          let pa = array.at(rc.args, ai);
          var is_ph = 0;
          if pa.k == ast.K_SYM {
            if pa.name == "__pipe_ph__" { is_ph = 1 }
          };
          if is_ph == 1 { vec.push(all, left) } else { vec.push(all, pa) };
          ai = ai + 1
        };
        left = __call(tok, rc.callee, vec.to_array(all), rc.type_args)
      } else {
        let pname = string.format("__pipe_{}_{}", [tok.line, tok.col]);
        let decl = __let(tok, pname, left, null);
        let all<vec<Node>> = vec.new();
        var ai = 0;
        while ai < array.len(rc.args) {
          let pa = array.at(rc.args, ai);
          var is_ph = 0;
          if pa.k == ast.K_SYM {
            if pa.name == "__pipe_ph__" { is_ph = 1 }
          };
          if is_ph == 1 { vec.push(all, __sym(tok, pname)) } else { vec.push(all, pa) };
          ai = ai + 1
        };
        let call_n = __call(tok, rc.callee, vec.to_array(all), rc.type_args);
        let tail = __expr_stmt(tok, call_n, 0);
        let bstmts<vec<Node>> = vec.new();
        vec.push(bstmts, decl);
        vec.push(bstmts, tail);
        left = __block(tok, vec.to_array(bstmts))
      }
    } else {
      let inlined = __try_inline_pure_flow(tok, right, left);
      if inlined is not null { left = inlined }
      else { left = __call(tok, right, [left], []) }
    }
  };
  left
};

;; 容器写入 / 注入 `<|`（低于 `|>`，高于 `=`，左结合）：
;;   out <| raw |> parse |> transform  ≡  out <| ((raw |> parse) |> transform)
;;   xs <| 1 <| 2                       ≡  (xs <| 1) <| 2
let __parse_sink = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  var left = __parse_pipe(st);
  while __peek(st, 0).text == "<" and __peek(st, 1).text == "|" {
    let tok = __peek(st, 0);
    __advance(st);
    __advance(st);
    let right = __parse_pipe(st);
    left = __binary(tok, "<|", left, right)
  };
  left
};

let __parse_bitxor = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  __parse_binary_level(st, __parse_bitand, ["^"])
};

let __parse_bitand = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  __parse_binary_level(st, __parse_shift, ["&"])
};

let __parse_shift = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  __parse_binary_level(st, __parse_add, ["<<", ">>"])
};

let __parse_add = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  __parse_binary_level(st, __parse_mul, ["+", "-"])
};

let __parse_mul = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  __parse_binary_level(st, __parse_unary, ["*", "/", "%"])
};

let __parse_expr = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  __enter_nesting(st);
  let node = __parse_sink(st);
  __leave_nesting(st);
  node
};

;; 一元 `-` / `~`。递归调用自己，所以 `--5` 也成立。
let __parse_unary = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __peek(st, 0);
  if tok.kind == lexer.TK_OP and (tok.text == "-" or tok.text == "~") {
    let op = tok.text;
    __advance(st);
    let x = __parse_unary(st);
    ;; 负号并入整数字面量（01 §7.1）：`-x` 里 x 是 Int 就折叠成 Int(-x)，
    ;; 这样 9223372036854775808 这种"绝对值超 INT_MAX"的写法能表示 INT_MIN。
    ;; 越界状态 big=2 不折（它的值已经不可靠，留给 _check_int_literals 报）。
    if op == "-" {
      if x.k == ast.K_INT {
        if x.big != 2 {
          x.big = 0;
          return __int(tok, 0 - x.val, 0)
        }
      }
    };
    return __unary(tok, op, x)
  };
  __parse_postfix(st)
};

;; `f<T, U>(...)`：泛型调用显式类型实参。
let __looks_like_generic_call = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let c = __scan_cursor(st.tokens, st.pos);
  if __scan_type_list(c) == 0 { return 0 };
  if __cur_text(c) != "(" { return 0 };
  1
};

let __looks_like_trait_method_call = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let c = __scan_cursor(st.tokens, st.pos);
  if __scan_type_list(c) == 0 { return 0 };
  if __cur_text(c) != "." { return 0 };
  1
};

let __looks_like_flow_literal = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let c = __scan_cursor(st.tokens, st.pos + 1);
  if __scan_type_list(c) == 0 { return 0 };
  if __cur_text(c) != "[" { return 0 };
  1
};

;; `expr?` 脱糖：外层函数返回 Result/Option 时，错误/空值早返回，成功取值。
let __try_sugar = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>,  let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>,  let expr<Node>)<Node> {
  if vec.len(__lambda_rets) == 0 {
    __error_at(st, "'?' is only allowed inside a function", tok)
  };
  let rk = vec.get(__lambda_rets, vec.len(__lambda_rets) - 1);
  if rk == "" {
    __error_at(st, "'?' requires the enclosing function to return Result or Option", tok)
  };
  let ln = tok.line;
  let cl = tok.col;
  let tmpname = string.format("__try_{}_{}", [ln, cl]);
  let decl = record[ k: ast.K_LET, line: ln, col: cl,
                     name: tmpname, value: expr, types: null ];
  let sym = record[ k: ast.K_SYM, line: ln, col: cl, name: tmpname ];
  let one = record[ k: ast.K_INT, line: ln, col: cl, val: 1, big: 0 ];
  let zero = record[ k: ast.K_INT, line: ln, col: cl, val: 0, big: 0 ];
  var tagfield = "k";
  var tagval<Node> = one;
  var ret_node<Node> = record[ k: ast.K_RETURN, line: ln, col: cl, value: one ];
  if rk == "result" {
    let fk = record[ k: ast.K_FIELD, line: ln, col: cl, recv: sym, name: "k" ];
    tagfield = "k";
    let fe = record[ k: ast.K_FIELD, line: ln, col: cl + 100000, recv: sym, name: "error" ];
    let f1 = record[ name: "k", value: one, line: ln, col: cl ];
    let f2 = record[ name: "error", value: fe, line: ln, col: cl ];
    let flds<vec<record[name:str, value:Node, line:int, col:int]>> = vec.new();
    vec.push(flds, f1);
    vec.push(flds, f2);
    let recv = record[ k: ast.K_RECORD, line: ln, col: cl, fields: vec.to_array(flds) ];
    let ret = record[ k: ast.K_RETURN, line: ln, col: cl, value: recv ];
    let cond = record[ k: ast.K_COMPARE, line: ln, col: cl, op: "==",
                       l: fk, r: one ];
    let then_body<vec<Node>> = vec.new();
    __defer_emit(st.lambda_depth, st.loop_depth, 0, then_body);
    vec.push(then_body, ret);
    let thenb = record[ k: ast.K_BLOCK, line: ln, col: cl, body: vec.to_array(then_body) ];
    let ifn = record[ k: ast.K_IF, line: ln, col: cl, cond: cond,
                      then: thenb, els: null ];
    let ifs = record[ k: ast.K_EXPR_STMT, line: ln, col: cl, expr: ifn, semi: 1 ];
    let fv = record[ k: ast.K_FIELD, line: ln, col: cl + 200000, recv: sym, name: "value" ];
    let tail = record[ k: ast.K_EXPR_STMT, line: ln, col: cl, expr: fv, semi: 0 ];
    let body<vec<Node>> = vec.new();
    vec.push(body, decl);
    vec.push(body, ifs);
    vec.push(body, tail);
    return record[ k: ast.K_BLOCK, line: ln, col: cl, body: vec.to_array(body) ]
  };
  let fh = record[ k: ast.K_FIELD, line: ln, col: cl, recv: sym, name: "has" ];
  let f0 = record[ name: "has", value: zero, line: ln, col: cl ];
  let nonef<vec<record[name:str, value:Node, line:int, col:int]>> = vec.new();
  vec.push(nonef, f0);
  let nonerec = record[ k: ast.K_RECORD, line: ln, col: cl, fields: vec.to_array(nonef) ];
  let ret = record[ k: ast.K_RETURN, line: ln, col: cl, value: nonerec ];
  let cond = record[ k: ast.K_COMPARE, line: ln, col: cl, op: "==",
                     l: fh, r: zero ];
  let then_body<vec<Node>> = vec.new();
  __defer_emit(st.lambda_depth, st.loop_depth, 0, then_body);
  vec.push(then_body, ret);
  let thenb = record[ k: ast.K_BLOCK, line: ln, col: cl, body: vec.to_array(then_body) ];
  let ifn = record[ k: ast.K_IF, line: ln, col: cl, cond: cond,
                    then: thenb, els: null ];
  let ifs = record[ k: ast.K_EXPR_STMT, line: ln, col: cl, expr: ifn, semi: 1 ];
  let fv = record[ k: ast.K_FIELD, line: ln, col: cl + 200000, recv: sym, name: "value" ];
  let tail = record[ k: ast.K_EXPR_STMT, line: ln, col: cl, expr: fv, semi: 0 ];
  let body<vec<Node>> = vec.new();
  vec.push(body, decl);
  vec.push(body, ifs);
  vec.push(body, tail);
  record[ k: ast.K_BLOCK, line: ln, col: cl, body: vec.to_array(body) ]
};

;; 后缀：调用 / 索引 / 成员，绑定最紧、左结合（00 §3）。
;; 这里逐次判 tok.text，不要求 kind —— stage0 也是这么写的，反正符号只在
;; 这几种 kind 上出现。
let __parse_postfix = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  var node = __parse_primary(st);
  var looping = 1;
  while looping == 1 {
    let tok = __peek(st, 0);
    if tok.text == "(" {
      __advance(st);
      let args = __parse_arguments(st);
      if node.k == ast.K_SYM and array.len(args) == 1 and vec.len(__lambda_rets) > 0 {
        let ns = node;
        if ns.name == "err"
           and vec.get(__lambda_rets, vec.len(__lambda_rets) - 1) == "result"
           and __is_bound(st, "err") == 0 {
          node = __record(tok, [
            record[ name: "k", value: __int(tok, 1, 0), line: tok.line, col: tok.col ],
            record[ name: "error", value: array.at(args, 0), line: tok.line, col: tok.col ],
          ])
        } else {
          node = __call(tok, node, args, [])
        }
      } else {
        node = __call(tok, node, args, [])
      }
    } else if tok.text == "[" {
      if __in_match_subject > 0 and __looks_like_match_arms(st, st.pos) == 1 {
        looping = 0
      } else {
        __advance(st);
        let index = __parse_expr(st);
        __expect_text(st, "]");
        node = __index_node(tok, node, index)
      }
    } else if tok.text == "." {
      if __peek(st, 1).text == "." { return node };
      __advance(st);
      let name_tok = __expect_name(st, "a field name");
      let fname = name_tok.text;
      var is_mod_recv = 0;
      let recv_node = node;
      if recv_node.k == ast.K_SYM {
        let rn = recv_node;
        if map.has(__ufcs_modules, rn.name) == 1 { is_mod_recv = 1 }
      };
      if (__at_text(st, "(") == 1
          or (__at_text(st, "<") == 1 and __looks_like_generic_call(st) == 1))
         and map.has(__ufcs_names, fname) == 1 and is_mod_recv == 0 {
        var targs<arr<NodeType>> = [];
        if __at_text(st, "<") == 1 {
          targs = __parse_typeset(st);
          __expect_text(st, "(")
        } else {
          __advance(st)
        };
        let call_tok = name_tok;
        let rest = __parse_arguments(st);
        let all<vec<Node>> = vec.new();
        vec.push(all, recv_node);
        var ai = 0;
        while ai < array.len(rest) {
          vec.push(all, array.at(rest, ai));
          ai = ai + 1
        };
        node = __call(call_tok, __sym(name_tok, fname), vec.to_array(all), targs)
      } else {
        node = __field_node(name_tok, node, fname)
      }
    } else if tok.text == "?" {
      __advance(st);
      node = __try_sugar(st, tok, node)
    } else if tok.text == "<" and node.k == ast.K_SYM and __looks_like_trait_method_call(st) == 1 {
      let targs = __parse_typeset(st);
      __expect_text(st, ".");
      let mtok = __expect_name(st, "a trait method name");
      __expect_text(st, "(");
      node = __call(mtok, __field_node(mtok, node, mtok.text), __parse_arguments(st), targs)
    } else if tok.text == "<" and __looks_like_generic_call(st) == 1 {
      let targs = __parse_typeset(st);
      __expect_text(st, "(");
      node = __call(tok, node, __parse_arguments(st), targs)
    } else if tok.text == "<" and __looks_like_cast(st) == 1 {
      __advance(st);
      let target = __parse_type(st);
      __expect_gt(st);
      node = __cast(tok, node, target)
    } else {
      looping = 0
    }
  };
  node
};

;; 调用实参：`( expr, expr )`。这里不允许末尾逗号（00 §3 未开这个口）。
let __parse_arguments = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<arr<Node>> {
  let args = vec.new();
  if __eat_text(st, ")") is not null { return vec.to_array(args) };
  let saved_pipe = __pipe_rhs_depth;
  var done = 0;
  while done == 0 {
    if saved_pipe > 0 and __peek(st, 0).text == "-" and (__peek(st, 1).text == "," or __peek(st, 1).text == ")") {
      let mtok = __advance(st);
      vec.push(args, __sym(mtok, "__pipe_ph__"))
    } else {
      __pipe_rhs_depth = 0;
      vec.push(args, __parse_expr(st));
      __pipe_rhs_depth = saved_pipe
    };
    let comma = __eat_text(st, ",");
    if comma is null {
      __expect_text_as(st, ")", "')' or ','");
      done = 1
    }
  };
  vec.to_array(args)
};

;; 主表达式。关键字分发全在这里；顺序与 stage0 的 _parse_primary 一致。
let __parse_primary = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __peek(st, 0);

  if tok.kind == lexer.TK_INT {
    let node = __int(__advance(st), tok.ival, tok.big);
    vec.push(st.ints, node);
    return node
  };
  if tok.kind == lexer.TK_FLOAT { return __float(__advance(st), tok.fval) };
  if tok.kind == lexer.TK_STR { return __str(__advance(st), tok.sval) };

  if tok.kind == lexer.TK_IDENT {
    let text = tok.text;

    let kw = __kw_id(text);
    if kw == 18 {
      __advance(st);
      return __null(tok)
    };
    if kw == 7 { return __parse_if(st) };
    if kw == 9 { return __parse_while(st) };
    if kw == 10 { return __parse_for(st) };
    if kw == 12 { return __parse_match(st) };
    if kw == 13 { return __parse_record_literal(st) };
    if kw == 1 { return __parse_lambda(st) };

    ;; FFI 绑定表达式（07 §2/§3/§8）。都是普通表达式，任何位置可写。
    if kw == 23 { return __parse_c_bind_func(st) };
    if kw == 24 { return __parse_c_bind_value(st) };
    if kw == 25 { return __parse_c_bind_field(st, "c_bind_field") };
    if kw == 26 {
      return __parse_c_bind_field(st, "c_bind_field_set")
    };
    if kw == 27 { return __parse_c_bind_deref(st, "c_bind_deref") };
    if kw == 28 {
      return __parse_c_bind_deref(st, "c_bind_deref_set")
    };
    if kw == 29 { return __parse_c_bind_alloc(st) };

    ;; import 是表达式，但位置受限：只允许顶层 `let x = import("m")` 的
    ;; 整个右侧（04 §2.1、08 §4）。位置合法性靠 st.import_ok 判；更深一层
    ;; 的检查（右侧不是整个 Import）在扫描后 validate 里。
    if kw == 19 {
      if st.import_ok == 0 {
        __error_at(st,
                   "import is only allowed in a top-level 'let x = import(\"m\")'",
                   tok)
      };
      __advance(st);
      __expect_text(st, "(");
      let module_tok = __expect_kind(st, lexer.TK_STR, "a module name string");
      __expect_text(st, ")");
      return __import_node(tok, module_tok.sval)
    };

    ;; 其余保留字不能当表达式。
    if kw == 0 and text == "_" {
      __error_at(st, "'_' is only a wildcard pattern, not an expression", tok)
    };
    if (kw >= 1 and kw <= 24) or kw == 31 {
      __error_at(st, string.format("expected expression, got keyword '{}'",
                                   [text]), tok)
    };
    if text == "true" and __is_bound(st, "true") == 0 {
      __advance(st);
      return __cast(tok, __int(tok, 1, 0), __type_node("bool", [], [], 0))
    };
    if text == "false" and __is_bound(st, "false") == 0 {
      __advance(st);
      return __cast(tok, __int(tok, 0, 0), __type_node("bool", [], [], 0))
    };
    if text == "step" and __looks_like_step_expr(st) == 1 {
      __next_is_step = 1;
      return __parse_lambda(st)
    };
    if text == "flow" and __peek(st, 1).text == "<" and __looks_like_flow_literal(st) == 1 {
      return __parse_flow_literal(st)
    };
    if text == "flow" and __looks_like_flow_block(st) == 1 {
      return __parse_flow_block(st)
    };
    __advance(st);
    return __sym(tok, text)
  };

  ;; 分组、块、数组
  if tok.text == "(" {
    __advance(st);
    let inner = __parse_expr(st);
    __expect_text(st, ")");
    return inner
  };
  if tok.text == "{" { return __parse_block(st) };
  if tok.text == "[" { return __parse_array_literal(st) };

  __error(st, string.format("expected expression, got {}", [__describe(tok)]));
  __null(tok)
};

;; ── if / while / for / match ──────────────────────────────────────────

let __parse_if = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let cond = __parse_expr(st);
  let then = __parse_block(st);
  let els = __parse_if_els(st);
  ;; else 分支的分派放在未标注 helper 里，避免异构 AST 节点在本地变量处
  ;; 触发严格 record 形状检查。
  ;;
  ;;
  ;;
  ;;
  ;;
  ;;
  __if(tok, cond, then, els)
};

let __parse_while = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let cond = __parse_expr(st);
  st.loop_depth = st.loop_depth + 1;
  let body = __parse_block(st);
  st.loop_depth = st.loop_depth - 1;
  __while(tok, cond, body)
};

;; `for (let|var) NAME in EXPR block`。
;; 循环变量只在循环体里可见、每轮新建（01 §4.2）；它与循环体局部名共用
;; 一个块（09 §5.8），所以：先 push 作用域 → 声明循环变量 → 解析块时
;; 不再 push。
let __build_range_branch = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let mode<str>, let vname<str>, let types<arr<NodeType>?>, let init_expr<Node>, let step_expr<Node>, let stop_op<str>, let bound_expr<Node>, let body<record[k:int, line:int, col:int, body:arr<Node>]>)<record[k:int, line:int, col:int, body:arr<Node>]> {
  let rn_i = string.format("__ri_{}_{}", [tok.line, tok.col]);
  let rn_f = string.format("__rf_{}_{}", [tok.line, tok.col]);
  let sym_i = __sym(tok, rn_i);
  let sym_f = __sym(tok, rn_f);
  let one = __int(tok, 1, 0);
  let zero = __int(tok, 0, 0);
  let wstmts<vec<Node>> = vec.new();
  vec.push(wstmts, __expr_stmt(tok, __if(tok, __compare(tok, "==", sym_f, one),
                        __block(tok, [__assign(tok, sym_f, zero)]),
                        __block(tok, [__assign(tok, sym_i, __binary(tok, "+", sym_i, step_expr))])), 1));
  vec.push(wstmts, __expr_stmt(tok, __if(tok, __compare(tok, stop_op, sym_i, bound_expr),
                        __block(tok, [__break(tok)]), null), 1));
  if mode == "var" {
    vec.push(wstmts, __var(tok, vname, sym_i, types))
  } else {
    vec.push(wstmts, __let(tok, vname, sym_i, types))
  };
  var bi = 0;
  while bi < array.len(body.body) {
    vec.push(wstmts, array.at(body.body, bi));
    bi = bi + 1
  };
  let loop_node = __while(tok, one, __block(tok, vec.to_array(wstmts)));
  __block(tok, [
    __var(tok, rn_i, init_expr, null),
    __var(tok, rn_f, one, null),
    __expr_stmt(tok, loop_node, 1),
  ])
};

let __parse_for = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let mode_tok = __peek(st, 0);
  var mode = "let";
  if mode_tok.kind == lexer.TK_IDENT
     and (mode_tok.text == "let" or mode_tok.text == "var") {
    let next_tok = __peek(st, 1);
    if next_tok.kind == lexer.TK_IDENT {
      mode = mode_tok.text;
      __advance(st)
    }
  };
  var name_tok = __expect_binding_name(st, "a loop variable name");
  var types = __parse_optional_typeset(st);
  var has_idx = 0;
  var idx_mode = "let";
  var idx_name = "";
  var idx_types<arr<NodeType>?> = null;
  if __eat_text(st, ",") is not null {
    has_idx = 1;
    idx_mode = mode;
    idx_name = name_tok.text;
    idx_types = types;
    mode = "let";
    let mt2 = __peek(st, 0);
    if mt2.kind == lexer.TK_IDENT
       and (mt2.text == "let" or mt2.text == "var") {
      if __peek(st, 1).kind == lexer.TK_IDENT {
        mode = mt2.text;
        __advance(st)
      }
    };
    name_tok = __expect_binding_name(st, "a loop value variable name");
    types = __parse_optional_typeset(st)
  };
  if has_idx == 1 and idx_name == "_" and idx_mode == "var" {
    __error_at(st, "'_' discard binding cannot be mutable", tok)
  };
  if name_tok.text == "_" and mode == "var" {
    __error_at(st, "'_' discard binding cannot be mutable", name_tok)
  };
  __expect_text_as(st, "in", "'in' after the loop variable");
  let iter = __parse_expr(st);
  var is_range = 0;
  var end_expr<Node?> = null;
  var step_expr<Node?> = null;
  if __peek(st, 0).text == "." and __peek(st, 1).text == "." {
    is_range = 1;
    __advance(st);
    __advance(st);
    end_expr = __parse_expr(st);
    if __eat_text(st, ":") is not null {
      step_expr = __parse_expr(st)
    }
  };

  __push_scope(st);
  if has_idx == 1 {
    if idx_name == "_" {
      idx_name = string.format("__wild_fi_{}_{}_{}", [tok.line, tok.col, st.pos])
    } else {
      __declare(st, idx_name, name_tok.line, name_tok.col)
    }
  };
  var val_name = name_tok.text;
  if val_name == "_" {
    val_name = string.format("__wild_fv_{}_{}_{}", [name_tok.line, name_tok.col, st.pos])
  } else {
    __declare(st, val_name, name_tok.line, name_tok.col)
  };
  st.loop_depth = st.loop_depth + 1;
  var body = __parse_block_no_scope(st);
  st.loop_depth = st.loop_depth - 1;
  __pop_scope(st);

  var fi_name = "";
  if has_idx == 1 {
    fi_name = string.format("__fi_{}_{}", [tok.line, tok.col]);
    let fi_sym = __sym(tok, fi_name);
    let one = __int(tok, 1, 0);
    let bstmts<vec<Node>> = vec.new();
    if idx_mode == "var" {
      vec.push(bstmts, __var(tok, idx_name, fi_sym, idx_types))
    } else {
      vec.push(bstmts, __let(tok, idx_name, fi_sym, idx_types))
    };
    vec.push(bstmts, __assign(tok, fi_sym, __binary(tok, "+", fi_sym, one)));
    var bi = 0;
    while bi < array.len(body.body) {
      vec.push(bstmts, array.at(body.body, bi));
      bi = bi + 1
    };
    body = __block(tok, vec.to_array(bstmts))
  };

  var loop_expr<Node> = __for(tok, mode, val_name, iter, body, types);
  if is_range == 1 and end_expr is not null {
    let rn_s = string.format("__rs_{}_{}", [tok.line, tok.col]);
    let rn_e = string.format("__re_{}_{}", [tok.line, tok.col]);
    let sym_s = __sym(tok, rn_s);
    let sym_e = __sym(tok, rn_e);
    if step_expr is null {
      let one = __int(tok, 1, 0);
      let br = __build_range_branch(tok, mode, val_name, types, sym_s, one, ">=", sym_e, body);
      loop_expr = __block(tok, [
        __let(tok, rn_s, iter, null),
        __let(tok, rn_e, end_expr, null),
        __expr_stmt(tok, br, 1),
      ])
    } else {
      let rn_st = string.format("__rst_{}_{}", [tok.line, tok.col]);
      let sym_st = __sym(tok, rn_st);
      let zero = __int(tok, 0, 0);
      let one = __int(tok, 1, 0);
      let pos_br = __build_range_branch(tok, mode, val_name, types, sym_s, sym_st, ">=", sym_e, body);
      let neg_br = __build_range_branch(tok, mode, val_name, types, __binary(tok, "-", sym_e, one), sym_st, "<", sym_s, body);
      loop_expr = __block(tok, [
        __let(tok, rn_s, iter, null),
        __let(tok, rn_e, end_expr, null),
        __let(tok, rn_st, step_expr, null),
        __expr_stmt(tok, __if(tok, __compare(tok, ">", sym_st, zero), pos_br,
             __if(tok, __compare(tok, "<", sym_st, zero), neg_br, null)), 1),
      ])
    }
  };
  if has_idx == 1 {
    return __block(tok, [
      __var(tok, fi_name, __int(tok, 0, 0), null),
      __expr_stmt(tok, loop_expr, 1),
    ])
  };
  loop_expr
};

;; `match subject [ pattern (if guard)? : expr, … ]`
let __parse_match = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let saved_ms = __in_match_subject;
  __in_match_subject = 1;
  let subject = __parse_expr(st);
  __in_match_subject = saved_ms;
  __expect_text_as(st, "[", "'[' after match subject");
  let arms = vec.new();
  var unreachable_after_wild = 0;
  while __at_text(st, "]") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error(st, "unterminated match block")
    };
    let pattern = __parse_pattern(st);
    if unreachable_after_wild == 1 {
      diag.warning_at(st.file, pattern.line, pattern.col,
                      "unreachable match arm after '_'");
      unreachable_after_wild = 0
    };
    let guard = __parse_match_guard(st);
    __expect_text_as(st, ":", "':' after match pattern");
    let body = __parse_expr(st);
    vec.push(arms, __arm(pattern, guard, body));
    if pattern.k == ast.K_WILD and guard is null { unreachable_after_wild = 1 };
    __eat_text(st, ",")
  };
  __expect_text(st, "]");
  if vec.len(arms) == 0 { __error(st, "match needs at least one arm") };
  __match(tok, subject, vec.to_array(arms))
};

;; 模式只有三种：字面量、null、`_`（01 §4.3）。模式不引入任何名字。
let __parse_pattern = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __peek(st, 0);
  if tok.kind == lexer.TK_INT {
    let node = __int(__advance(st), tok.ival, tok.big);
    vec.push(st.ints, node);
    return node
  };
  if tok.kind == lexer.TK_FLOAT { return __float(__advance(st), tok.fval) };
  if tok.kind == lexer.TK_STR { return __str(__advance(st), tok.sval) };
  if tok.text == "-" {
    let nxt = __peek(st, 1);
    if nxt.kind == lexer.TK_INT or nxt.kind == lexer.TK_FLOAT {
      ;; 负数字面量模式：`-1 -> ...`。位置记在负号上（与 stage0 一致）。
      let minus = __advance(st);
      let num = __advance(st);
      if num.kind == lexer.TK_INT {
        var node = __int(minus, 0 - num.ival, 0);
        if num.big == 2 {
          node = __int(minus, 0 - num.ival, 2)
        };
        vec.push(st.ints, node);
        return node
      };
      return __float(minus, 0.0 - num.fval)
    }
  };
  if tok.kind == lexer.TK_IDENT and tok.text == "null" {
    __advance(st);
    return __null(tok)
  };
  if tok.kind == lexer.TK_IDENT and tok.text == "_" {
    __advance(st);
    return __wild(tok)
  };
  if tok.kind == lexer.TK_IDENT {
    __error_at(st, "match patterns are literals, null or '_'; a name cannot introduce a binding", tok)
  };
  __error(st, string.format("invalid match pattern: {}", [__describe(tok)]));
  __wild(tok)
};

;; `record[ name: expr, … ]`
let __parse_record_literal = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  __expect_text_as(st, "[", "'[' after record");
  let fields = vec.new();
  let seen = map.new();
  while __at_text(st, "]") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error(st, "unterminated record literal")
    };
    let name_tok = __expect_name(st, "a record field name");
    let name = name_tok.text;
    if map.has(seen, name) == 1 {
      __error_at(st, string.format("duplicate field: {}", [name]), name_tok)
    };
    map.put(seen, name, 1);
    __expect_text_as(st, ":", "':' after field name");
    let value = __parse_expr(st);
    vec.push(fields, __recfield(name, value, name_tok.line, name_tok.col));
    let comma = __eat_text(st, ",");
    if comma is null { break }
  };
  __expect_text(st, "]");
  __record(tok, vec.to_array(fields))
};

;; `[ elem, … ]`
let __parse_array_literal = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let elements = vec.new();
  while __at_text(st, "]") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error(st, "unterminated array literal")
    };
    vec.push(elements, __parse_expr(st));
    let comma = __eat_text(st, ",");
    if comma is null { break }
  };
  __expect_text(st, "]");
  __array(tok, vec.to_array(elements))
};

;; Workflow 语法糖：`flow<Ctx, E>[ s_add, "mul": s_mul if cond, on: hook, ...wf1 ]`
;; 在 parser 层脱糖为 std/core/flow 的标准块表达式。
let __parse_flow_literal = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let targs = __parse_typeset(st);
  let is_pure = if array.len(targs) == 1 { 1 } else { 0 };
  if array.len(targs) != 1 and array.len(targs) != 2 {
    __error(st, "flow<...> expects 1 (Ctx) or 2 (Ctx, E) type arguments")
  };
  let m_new = if is_pure == 1 { "pure_new" } else { "new" };
  let m_step = if is_pure == 1 { "pure_step" } else { "step" };
  let m_step_if = if is_pure == 1 { "pure_step_if" } else { "step_if" };
  let m_on_step = if is_pure == 1 { "pure_on_step" } else { "on_step" };
  let m_compose = if is_pure == 1 { "pure_compose" } else { "compose" };
  __expect_text(st, "[");
  let wfname = string.format("__wf_{}_{}", [tok.line, tok.col]);
  let flow_sym = __sym(tok, "__nb_flow");
  let wf_sym = __sym(tok, wfname);
  map.put(__flow_used, "__nb_flow", 1);
  let stmts<vec<Node>> = vec.new();
  let new_call = __call(tok, __field_node(tok, flow_sym, m_new), [], targs);
  vec.push(stmts, __var(tok, wfname, new_call, null));
  var step_idx = 0;
  while __at_text(st, "]") == 0 {
    let t0 = __peek(st, 0);
    if t0.kind == lexer.TK_EOF {
      __error(st, "unterminated flow literal")
    };
    if t0.text == "." and __peek(st, 1).text == "." and __peek(st, 2).text == "." {
      __advance(st);
      __advance(st);
      __advance(st);
      let other = __parse_expr(st);
      let comp = __call(t0, __field_node(t0, flow_sym, m_compose), [wf_sym, other], []);
      vec.push(stmts, __assign(t0, wf_sym, comp))
    } else if t0.kind == lexer.TK_IDENT and t0.text == "on" and __peek(st, 1).text == ":" {
      __advance(st);
      __advance(st);
      let hk = __parse_expr(st);
      let hcall = __call(t0, __field_node(t0, flow_sym, m_on_step), [wf_sym, hk], []);
      vec.push(stmts, __expr_stmt(t0, hcall, 1))
    } else {
      var sname = "";
      var has_name = 0;
      if t0.kind == lexer.TK_STR and __peek(st, 1).text == ":" {
        sname = t0.sval;
        has_name = 1;
        __advance(st);
        __advance(st)
      };
      let fn_expr = __parse_expr(st);
      if has_name == 0 {
        if fn_expr.k == ast.K_SYM {
          let fsym = fn_expr;
          sname = fsym.name
        } else {
          sname = string.format("step_{}", [step_idx])
        }
      };
      step_idx = step_idx + 1;
      let name_node = __str(t0, sname);
      if __peek(st, 0).kind == lexer.TK_IDENT and __peek(st, 0).text == "if" {
        __advance(st);
        let cond = __parse_expr(st);
        let sc = __call(t0, __field_node(t0, flow_sym, m_step_if),
                        [wf_sym, cond, name_node, fn_expr], []);
        vec.push(stmts, __expr_stmt(t0, sc, 1))
      } else {
        let sc = __call(t0, __field_node(t0, flow_sym, m_step),
                        [wf_sym, name_node, fn_expr], []);
        vec.push(stmts, __expr_stmt(t0, sc, 1))
      }
    };
    if __eat_text(st, ",") is null { break }
  };
  __expect_text(st, "]");
  vec.push(stmts, __expr_stmt(tok, wf_sym, 0));
  __block(tok, vec.to_array(stmts))
};

let __looks_like_step_expr = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let c = __scan_cursor(st.tokens, st.pos + 1);
  if __cur_text(c) == "<" {
    if __scan_type_list(c) == 0 { return 0 }
  };
  if __cur_text(c) != "(" { return 0 };
  var depth = 0;
  let tn = array.len(st.tokens);
  var p = c.pos;
  var closed = 0;
  while p < tn and closed == 0 {
    let tt = array.at(st.tokens, p).text;
    if tt == "(" { depth = depth + 1 }
    else if tt == ")" {
      depth = depth - 1;
      if depth == 0 { p = p + 1; closed = 1 }
    };
    if closed == 0 { p = p + 1 }
  };
  if closed == 0 { return 0 };
  if p >= tn { return 0 };
  if array.at(st.tokens, p).text == "{" { return 1 };
  if array.at(st.tokens, p).text == "<" {
    let c2 = __scan_cursor(st.tokens, p);
    if __scan_type_list(c2) == 1 and __cur_text(c2) == "{" { return 1 }
  };
  0
};

let __looks_like_flow_block = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  if __peek(st, 1).text == "{" { return 1 };
  if __peek(st, 1).text == "<" {
    let c = __scan_cursor(st.tokens, st.pos + 1);
    if __scan_type_list(c) == 1 and __cur_text(c) == "{" { return 1 }
  };
  0
};

let __parse_flow_operand = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let cur_name<str>)<Node> {
  if __peek(st, 0).text == "-" and (__peek(st, 1).text == "," or __peek(st, 1).text == "->" or __peek(st, 1).text == ";" or __peek(st, 1).text == "}") {
    let mt = __advance(st);
    return __sym(mt, cur_name)
  };
  __parse_postfix(st)
};

let __parse_flow_one_stmt = lmb (
  let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>,
  let cur_name<str>,
  let is_err_flow<int>,
  let hooks<vec<Node>>,
  let out_stmts<vec<Node>>
)<null> {
  let t0 = __peek(st, 0);
  if t0.kind == lexer.TK_IDENT and t0.text == "hook" {
    __advance(st);
    let hk = __parse_expr(st);
    vec.push(hooks, hk);
    __expect_text_as(st, ";", "';' after hook");
    return null
  };
  if t0.kind == lexer.TK_IDENT and t0.text == "if" {
    __advance(st);
    let cond = __parse_expr(st);
    __expect_text(st, "{");
    let then_stmts<vec<Node>> = vec.new();
    while __at_text(st, "}") == 0 {
      if __peek(st, 0).kind == lexer.TK_EOF { __error(st, "unterminated if branch in flow") };
      __parse_flow_one_stmt(st, cur_name, is_err_flow, hooks, then_stmts)
    };
    __expect_text(st, "}");
    var els_node<Node?> = null;
    if __peek(st, 0).kind == lexer.TK_IDENT and __peek(st, 0).text == "else" {
      __advance(st);
      if __peek(st, 0).kind == lexer.TK_IDENT and __peek(st, 0).text == "if" {
        let ei_stmts<vec<Node>> = vec.new();
        __parse_flow_one_stmt(st, cur_name, is_err_flow, hooks, ei_stmts);
        els_node = __block(t0, vec.to_array(ei_stmts))
      } else {
        __expect_text(st, "{");
        let els_stmts<vec<Node>> = vec.new();
        while __at_text(st, "}") == 0 {
          if __peek(st, 0).kind == lexer.TK_EOF { __error(st, "unterminated else branch in flow") };
          __parse_flow_one_stmt(st, cur_name, is_err_flow, hooks, els_stmts)
        };
        __expect_text(st, "}");
        els_node = __block(t0, vec.to_array(els_stmts))
      }
    };
    __eat_text(st, ";");
    vec.push(out_stmts, __expr_stmt(t0, __if(t0, cond, __block(t0, vec.to_array(then_stmts)), els_node), 1));
    return null
  };
  if t0.kind == lexer.TK_IDENT and t0.text == "match" {
    __advance(st);
    __in_match_subject = __in_match_subject + 1;
    let subj = __parse_expr(st);
    __in_match_subject = __in_match_subject - 1;
    __expect_text_as(st, "[", "'[' after match subject");
    let arms<vec<record[k:int, pattern:Node, guard:Node?, body:Node]>> = vec.new();
    while __at_text(st, "]") == 0 {
      if __peek(st, 0).kind == lexer.TK_EOF { __error(st, "unterminated match in flow") };
      let ptok = __peek(st, 0);
      let pat = __parse_pattern(st);
      var guard<Node?> = null;
      if __peek(st, 0).kind == lexer.TK_IDENT and __peek(st, 0).text == "if" {
        __advance(st);
        guard = __parse_expr(st)
      };
      __expect_text_as(st, ":", "':' after match pattern");
      let arm_stmts<vec<Node>> = vec.new();
      if __at_text(st, "{") == 1 {
        __advance(st);
        while __at_text(st, "}") == 0 {
          if __peek(st, 0).kind == lexer.TK_EOF { __error(st, "unterminated match arm in flow") };
          __parse_flow_one_stmt(st, cur_name, is_err_flow, hooks, arm_stmts)
        };
        __expect_text(st, "}")
      } else {
        __parse_flow_one_stmt(st, cur_name, is_err_flow, hooks, arm_stmts)
      };
      vec.push(arms, __arm(pat, guard, __block(ptok, vec.to_array(arm_stmts))));
      if __eat_text(st, ",") is null { break }
    };
    __expect_text(st, "]");
    __eat_text(st, ";");
    vec.push(out_stmts, __expr_stmt(t0, __match(t0, subj, vec.to_array(arms)), 1));
    return null
  };
  ;; 流注入语句：`a, b -> step_fn -> c, d;` 或具名子流 `sub_flow;`
  let ins<vec<Node>> = vec.new();
  vec.push(ins, __parse_flow_operand(st, cur_name));
  while __eat_text(st, ",") is not null {
    vec.push(ins, __parse_flow_operand(st, cur_name))
  };
  if __peek(st, 0).text != "->" {
    if vec.len(ins) != 1 {
      __error_at(st, "expected '->' after multiple flow inputs", __peek(st, 0))
    };
    let sub_e = vec.get(ins, 0);
    __expect_text_as(st, ";", "';' after flow statement");
    let sub_call = __call(t0, sub_e, [], []);
    if is_err_flow == 1 {
      let sfn = string.format("__fsf_{}_{}_{}", [t0.line, t0.col, st.pos]);
      let sfs = __sym(t0, sfn);
      vec.push(out_stmts, __let(t0, sfn, sub_call, null));
      let cond = __compare(t0, "==", __field_node(t0, sfs, "k"), __int(t0, 1, 0));
      let ret_err = __return(t0, sfs);
      vec.push(out_stmts, __expr_stmt(t0, __if(t0, cond, __block(t0, [ret_err]), null), 1))
    } else {
      vec.push(out_stmts, __expr_stmt(t0, sub_call, 1))
    };
    return null
  };
  __advance(st);
  let step_expr = __parse_postfix(st);
  var sname = "step";
  if step_expr.k == ast.K_SYM {
    let ss = step_expr;
    sname = ss.name
  };
  var hi = 0;
  while hi < vec.len(hooks) {
    let hk_expr = vec.get(hooks, hi);
    vec.push(out_stmts, __expr_stmt(t0, __call(t0, hk_expr, [__str(t0, sname)], []), 1));
    hi = hi + 1
  };
  let outs<vec<Node>> = vec.new();
  if __peek(st, 0).text == "->" {
    __advance(st);
    vec.push(outs, __parse_flow_operand(st, cur_name));
    while __eat_text(st, ",") is not null {
      vec.push(outs, __parse_flow_operand(st, cur_name))
    }
  };
  __expect_text_as(st, ";", "';' after flow step");
  let fc_mark<arr<NodeType>> = [__type_node("__nb_flow_call__", [], [], 0)];
  let scall = __call(t0, step_expr, vec.to_array(ins), fc_mark);
  let val_name = string.format("__fv_{}_{}_{}", [t0.line, t0.col, st.pos]);
  let val_sym = __sym(t0, val_name);
  if is_err_flow == 1 {
    let res_name = string.format("__fr_{}_{}_{}", [t0.line, t0.col, st.pos]);
    let res_sym = __sym(t0, res_name);
    vec.push(out_stmts, __let(t0, res_name, scall, null));
    let cond = __compare(t0, "==", __field_node(t0, res_sym, "k"), __int(t0, 1, 0));
    let ret_err = __return(t0, res_sym);
    vec.push(out_stmts, __expr_stmt(t0, __if(t0, cond, __block(t0, [ret_err]), null), 1));
    vec.push(out_stmts, __let(t0, val_name, __field_node(t0, res_sym, "value"), null))
  } else {
    vec.push(out_stmts, __let(t0, val_name, scall, null))
  };
  var oi = 0;
  while oi < vec.len(outs) {
    let out_t = vec.get(outs, oi);
    var is_dash = 0;
    if out_t.k == ast.K_SYM {
      let os = out_t;
      if os.name == cur_name { is_dash = 1 }
    };
    if is_dash == 1 {
      vec.push(out_stmts, __assign(t0, __sym(t0, cur_name), val_sym))
    } else {
      vec.push(out_stmts, __expr_stmt(t0, __binary(t0, "<|", out_t, val_sym), 1))
    };
    oi = oi + 1
  };
  null
};

let __parse_flow_block = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  var is_err_flow = 0;
  var err_t<NodeType> = __type_node("str", [], [], 0);
  if __at_text(st, "<") == 1 {
    let targs = __parse_typeset(st);
    if array.len(targs) != 1 {
      __error_at(st, "flow<E> { ... } expects exactly 1 error type argument", tok)
    };
    is_err_flow = 1;
    err_t = array.at(targs, 0)
  };
  __expect_text(st, "{");
  let cur_name = string.format("__fl_cur_{}_{}", [tok.line, tok.col]);
  let hooks<vec<Node>> = vec.new();
  let stmts<vec<Node>> = vec.new();
  vec.push(stmts, __var(tok, cur_name, __null(tok), null));
  while __at_text(st, "}") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF { __error(st, "unterminated flow block") };
    __parse_flow_one_stmt(st, cur_name, is_err_flow, hooks, stmts)
  };
  __expect_text(st, "}");
  let ret_null_t = __type_node("null", [], [], 0);
  var ret_ts<arr<NodeType>> = [ret_null_t];
  if is_err_flow == 1 {
    let ok_rec = __record(tok, [
      record[ name: "k", value: __int(tok, 0, 0), line: tok.line, col: tok.col ],
      record[ name: "value", value: __null(tok), line: tok.line, col: tok.col ],
    ]);
    vec.push(stmts, __expr_stmt(tok, ok_rec, 0));
    ret_ts = [__type_node("Result", [ret_null_t, err_t], [], 0)]
  } else {
    vec.push(stmts, __expr_stmt(tok, __null(tok), 0))
  };
  __lambda(tok, [], __block(tok, vec.to_array(stmts)), 0, ret_ts, [], [])
};

;; 跳过配对的花括号块，不建 AST；返回 } 之后的 token 下标。
let __skip_block_tokens = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  var depth = 0;
  var pos = st.pos;
  var done = 0;
  let n = array.len(st.tokens);
  while pos < n and done == 0 {
    let t = array.at(st.tokens, pos);
    if t.text == "{" { depth = depth + 1 }
    else if t.text == "}" {
      depth = depth - 1;
      if depth == 0 { pos = pos + 1; done = 1 }
    };
    if done == 0 { pos = pos + 1 }
  };
  if done == 0 { __error(st, "unterminated lambda body") };
  pos
};

let __parse_lambda_params = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<vec<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>> {
  __expect_text_as(st, "(", "'(' for lambda parameters");
  let params<vec<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>> = vec.new();
  let seen = map.new();
  if __eat_text(st, ")") is null {
    var done = 0;
    while done == 0 {
      let mode_tok = __peek(st, 0);
      var mode = "let";
      if mode_tok.kind == lexer.TK_IDENT
         and (mode_tok.text == "let" or mode_tok.text == "var") {
        let next_tok = __peek(st, 1);
        if next_tok.kind == lexer.TK_IDENT {
          mode = mode_tok.text;
          __advance(st)
        }
      };
      let name_tok = __expect_binding_name(st, "a parameter name");
      var name = name_tok.text;
      if name == "_" {
        if mode == "var" {
          __error_at(st, "'_' discard binding cannot be mutable", name_tok)
        };
        name = string.format("__wild_p_{}_{}_{}", [name_tok.line, name_tok.col, st.pos])
      } else {
        if map.has(seen, name) == 1 {
          __error_at(st, string.format("duplicate parameter: {}", [name]),
                     name_tok)
        };
        map.put(seen, name, 1)
      };
      let types = __parse_optional_typeset(st);
      vec.push(params, __param(mode, name, name_tok.line, name_tok.col,
                               types));
      let comma = __eat_text(st, ",");
      if comma is null {
        __expect_text_as(st, ")", "')' or ','");
        done = 1
      }
    }
  };
  params
};

;; `lmb<T: <int,float>, U>(...)` 显式泛型参数列表。
let __looks_like_generic_params = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<int> {
  let c = __scan_cursor(st.tokens, st.pos);
  if __scan_expect(c, "<") == 0 { return 0 };
  if __cur_kind(c) != lexer.TK_IDENT { return 0 };
  var nm = __cur_text(c);
  if string.byte_at(nm, 0) < 65 or string.byte_at(nm, 0) > 90 { return 0 };
  __cur_advance(c);
  if __cur_text(c) == ":" {
    __cur_advance(c);
    if __cur_text(c) == "<" {
      if __scan_type_list(c) == 0 { return 0 }
    } else {
      if __scan_type(c) == 0 { return 0 }
    }
  };
  while __cur_text(c) == "," {
    __cur_advance(c);
    if __cur_kind(c) != lexer.TK_IDENT { return 0 };
    nm = __cur_text(c);
    if string.byte_at(nm, 0) < 65 or string.byte_at(nm, 0) > 90 { return 0 };
    __cur_advance(c);
    if __cur_text(c) == ":" {
      __cur_advance(c);
      if __cur_text(c) == "<" {
        if __scan_type_list(c) == 0 { return 0 }
      } else {
        if __scan_type(c) == 0 { return 0 }
      }
    }
  };
  if __scan_expect(c, ">") == 0 { return 0 };
  1
};

let __parse_generic_params = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<record[names:arr<str>, bounds:arr<arr<NodeType>>]> {
  __expect_text_as(st, "<", "'<' before generic parameters");
  let names<vec<str>> = vec.new();
  let bounds<vec<arr<NodeType>>> = vec.new();
  let seen = map.new();
  var done = 0;
  while done == 0 {
    let tok = __expect_name(st, "a type parameter name");
    if map.has(seen, tok.text) == 1 {
      __error_at(st, string.format("duplicate generic parameter: {}", [tok.text]), tok)
    };
    map.put(seen, tok.text, 1);
    vec.push(names, tok.text);
    if __eat_text(st, ":") is not null {
      if __at_text(st, "<") == 1 {
        vec.push(bounds, __parse_typeset(st))
      } else {
        vec.push(bounds, [__parse_type(st)])
      }
    } else {
      vec.push(bounds, [])
    };
    if __eat_text(st, ",") is null { done = 1 }
  };
  __expect_gt(st);
  record[ names: vec.to_array(names), bounds: vec.to_array(bounds) ]
};

;; `lmb (let p, var q) { ... }<T>`：()、{}、<> 三段允许任意顺序，
;; 每段最多一次；<> 是返回类型集合（可省略）。
let __parse_lambda = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  var params<vec<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>> = vec.new();
  var ret_types<arr<NodeType>?> = null;
  var generics<arr<str>> = [];
  var generic_bounds<arr<arr<NodeType>>> = [];
  var saw_g = 0;
  var saw_p = 0;
  var saw_b = 0;
  var saw_t = 0;
  var body_start = -1;
  var body_end = -1;
  var looping = 1;
  while looping == 1 {
    let t = __peek(st, 0);
    if saw_p == 0 and t.text == "(" {
      params = __parse_lambda_params(st);
      saw_p = 1
    } else if saw_p == 0 and saw_g == 0 and t.text == "<" and __looks_like_generic_params(st) == 1 {
      let gp = __parse_generic_params(st);
      generics = gp.names;
      generic_bounds = gp.bounds;
      saw_g = 1
    } else if saw_b == 0 and t.text == "{" {
      body_start = st.pos;
      st.pos = __skip_block_tokens(st);
      body_end = st.pos;
      saw_b = 1
    } else if saw_t == 0 and t.text == "<" and __looks_like_typeset(st) == 1 {
      ret_types = __parse_typeset(st);
      saw_t = 1
    } else {
      looping = 0
    }
  };
  let after_parts = st.pos;
  if saw_p == 0 {
    __error_at(st, "lambda needs a parameter list", tok)
  };
  if saw_b == 0 {
    __error_at(st, "lambda needs a body block", tok)
  };

  ;; 参数与函数体局部名在同一个块里（09 §2：函数体本身是一个块）。
  __push_scope(st);
  var i = 0;
  while i < vec.len(params) {
    let p = vec.get(params, i);
    __declare(st, p.name, p.line, p.col);
    i = i + 1
  };
  st.lambda_depth = st.lambda_depth + 1;
  let saved_import = st.import_ok;
  st.import_ok = 0;               ;; lambda 体里不允许 import
  let before_lmb = st.lmb_seen;
  st.lmb_seen = st.lmb_seen + 1;
  var rk = "";
  let rts_v = ret_types;
  if rts_v is not null {
    let rts = rts_v;
    if array.len(rts) == 1 {
      let rt = array.at(rts, 0);
      if map.has(__type_ret_kind, rt.name) == 1 {
        let kk = map.get(__type_ret_kind, rt.name);
        if kk != null { rk = kk }
      } else if rt.name == "Result" { rk = "result" }
      else if rt.name == "Option" { rk = "option" }
    }
  };
  vec.push(__lambda_rets, rk);
  st.pos = body_start;
  let body = __parse_block_no_scope(st);
  vec.pop(__lambda_rets);
  st.pos = after_parts;
  let is_step_lmb = __next_is_step;
  __next_is_step = 0;
  var has_lmb = 0;
  if st.lmb_seen > before_lmb + 1 { has_lmb = 1 };
  if is_step_lmb == 1 { has_lmb = has_lmb + 2 };
  st.import_ok = saved_import;
  st.lambda_depth = st.lambda_depth - 1;
  __pop_scope(st);
  __lambda(tok, vec.to_array(params), body, has_lmb, ret_types, generics,
           generic_bounds)
};

;; ═══════════════════════════════════════════════════════════════════════
;; FFI 绑定表达式（07 §2/§3/§8）
;; ═══════════════════════════════════════════════════════════════════════
;; 这些不是关键字，是"长得像调用"的特殊表达式；解析完就是普通节点，
;; 生成代码时由 lower 交给 glue。

;; `c_bind_func("sym", [role, …], ret)`
let __parse_c_bind_func = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  __expect_text(st, "(");
  let symbol_tok = __expect_kind(st, lexer.TK_STR, "a C symbol string");
  __expect_text(st, ",");
  __expect_text_as(st, "[", "'[' before parameter roles");
  let params = vec.new();
  if __eat_text(st, "]") is null {
    var done = 0;
    while done == 0 {
      let role_tok = __expect_kind(st, lexer.TK_IDENT, "a parameter role");
      let role = role_tok.text;
      if __is_param_role(role) == 0 {
        __error_at(st, string.format("unknown parameter role '{}'", [role]),
                   role_tok)
      };
      vec.push(params, role);
      let comma = __eat_text(st, ",");
      if comma is null {
        __expect_text_as(st, "]", "']' or ','");
        done = 1
      }
    }
  };
  __expect_text(st, ",");
  let ret = __parse_return_role(st, 0);
  __expect_text(st, ")");
  let param_list = vec.to_array(params);
  __validate_bind_func(st, symbol_tok, param_list, ret);
  __bind_func(tok, symbol_tok.sval, param_list, ret)
};

;; `c_bind_value("sym", ret)`
let __parse_c_bind_value = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  __expect_text(st, "(");
  let symbol_tok = __expect_kind(st, lexer.TK_STR, "a C symbol string");
  __expect_text(st, ",");
  let ret = __parse_return_role(st, 1);
  __expect_text(st, ")");
  __check_c_symbol(st, symbol_tok);
  __bind_value(tok, symbol_tok.sval, ret)
};

;; `c_bind_field(T, f, role)` / `c_bind_field_set(T, f, role)`
;;
;; 读角色集合与写角色集合不同（07 §8）：读字段可以是 int/float/handle/str，
;; 写字段只收标量 int/float（C 隐式转换到字段类型，不做宽度校验）。
let __parse_c_bind_field = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let what<str>)<Node> {
  let tok = __advance(st);
  __expect_text(st, "(");
  let type_tok = __expect_kind(st, lexer.TK_STR, "a C type name string");
  __expect_text(st, ",");
  let field_tok = __expect_kind(st, lexer.TK_STR, "a C field name string");
  __expect_text(st, ",");
  let role_tok = __expect_kind(st, lexer.TK_IDENT, "a field role");
  let role = role_tok.text;
  var allowed = 0;
  if what == "c_bind_field" {
    allowed = __is_field_role(role)
  } else {
    allowed = __is_scalar_role(role)
  };
  if allowed == 0 {
    __error_at(st, string.format("unknown {} role '{}'", [what, role]),
               role_tok)
  };
  __expect_text(st, ")");
  let ctype = __check_c_type(st, type_tok);
  let field = __check_c_field(st, field_tok);
  if what == "c_bind_field" {
    return __bind_field(tok, ctype, field, role)
  };
  __bind_field_set(tok, ctype, field, role)
};

;; `c_bind_deref(T, role)` / `c_bind_deref_set(T, role)`
let __parse_c_bind_deref = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let what<str>)<Node> {
  let tok = __advance(st);
  __expect_text(st, "(");
  let type_tok = __expect_kind(st, lexer.TK_STR, "a C type name string");
  __expect_text(st, ",");
  let role_tok = __expect_kind(st, lexer.TK_IDENT, "a deref role");
  let role = role_tok.text;
  if __is_scalar_role(role) == 0 {
    __error_at(st, string.format("unknown {} role '{}'", [what, role]),
               role_tok)
  };
  __expect_text(st, ")");
  let ctype = __check_c_type(st, type_tok);
  if what == "c_bind_deref" {
    return __bind_deref(tok, ctype, role)
  };
  __bind_deref_set(tok, ctype, role)
};

;; `c_bind_alloc(T)`：0 参函数值，arena 里分配 sizeof(T) 并清零。
let __parse_c_bind_alloc = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  __expect_text(st, "(");
  let type_tok = __expect_kind(st, lexer.TK_STR, "a C type name string");
  __expect_text(st, ")");
  __bind_alloc(tok, __check_c_type(st, type_tok))
};

;; 返回角色：value/int/float/str/handle/handle!/status/bytes/none。
;; `handle!` 由两个 token（IDENT "handle" + PUNCT "!"）拼成，特殊处理。
let __parse_return_role = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let after_value<int>)<str> {
  let tok = __expect_kind(st, lexer.TK_IDENT, "a return role");
  var role = tok.text;
  if role == "handle" and __at_text(st, "!") == 1 {
    __advance(st);
    role = "handle!"
  };
  if __is_return_role(role) == 0 {
    __error_at(st, string.format("unknown return role '{}'", [role]), tok)
  };
  if after_value == 1
     and (role == "status" or role == "bytes" or role == "none") {
    __error_at(st, string.format("c_bind_value cannot use return role '{}'",
                                 [role]), tok)
  };
  role
};

;; 数组里等于 value 的元素个数（stage0 的 params.count(x)）。
let __count_in = lmb (let items<arr<str>>, let value<str>)<int> {
  var count = 0;
  var i = 0;
  while i < array.len(items) {
    if array.at(items, i) == value { count = count + 1 };
    i = i + 1
  };
  count
};

;; c_bind_func 的角色组合硬规则（07 §2、§3）。错误位置都落在符号串上，
;; 与 stage0 一致（那条字符串是最能指出"哪个绑定写错了"的位置）。
let __validate_bind_func = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let symbol_tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let params<arr<str>>, let ret<str>)<null> {
  __check_c_symbol(st, symbol_tok);
  if __count_in(params, "out_bytes") > 1 {
    __error_at(st, "at most one out_bytes parameter", symbol_tok)
  };
  if __count_in(params, "out_buf") > 1 {
    __error_at(st, "at most one out_buf parameter", symbol_tok)
  };
  if __count_in(params, "out_bytes") > 0
     and __count_in(params, "out_buf") > 0 {
    __error_at(st, "out_bytes and out_buf cannot be combined", symbol_tok)
  };
  if __count_in(params, "rest") > 0 {
    if array.at(params, array.len(params) - 1) != "rest" {
      __error_at(st, "rest must be the last parameter", symbol_tok)
    }
  };
  if __count_in(params, "rest") > 1 {
    __error_at(st, "at most one rest parameter", symbol_tok)
  };
  if ret == "bytes" and __count_in(params, "out_bytes") == 0
     and __count_in(params, "out_buf") == 0 {
    __error_at(st, "return role bytes needs an out_bytes or out_buf parameter", symbol_tok)
  };
  null
};

;; C 符号必须是普通 C 标识符：生成 glue 时直接当函数名用。
let __check_c_symbol = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<null> {
  let text = tok.sval;
  if __is_ascii(text) == 0 {
    __error_at(st, "C symbol must be ascii", tok)
  };
  if __is_c_name(text, 0) == 0 {
    __error_at(st, string.format("C symbol is not a valid identifier: {}",
                                 [text]), tok)
  };
  null
};

;; C 类型名原样拼进生成的 C（07 §4.1），只允许字母/数字/下划线/空格。
;; 错误消息里的 %r 在 Python 里会加单引号；语料里的类型名都不含引号/反斜杠，
;; 所以直接拼一对单引号就逐字一致。
let __check_c_type = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<str> {
  let text = tok.sval;
  if __is_ascii(text) == 0 {
    __error_at(st, "C type name must be ascii", tok)
  };
  if __is_c_name(text, 1) == 0 {
    __error_at(st, string.format(
      "C type name must be letters, digits, '_' or space: '{}'", [text]), tok)
  };
  text
};

;; 字段名必须是 C 标识符（07 §8.2 原样拼进去）。
let __check_c_field = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<str> {
  let text = tok.sval;
  if __is_ascii(text) == 0 {
    __error_at(st, "C field name must be ascii", tok)
  };
  if __is_c_name(text, 0) == 0 {
    __error_at(st, string.format(
      "C field name is not a valid identifier: '{}'", [text]), tok)
  };
  text
};

;; defer 栈工具（parser 期脱糖，块作用域；LIFO，return/break/continue 前插入）。
let __defer_any = lmb (let lambda_depth<int>, let loop_depth<int>, let mode<int>)<int> {
  var fi = vec.len(__defer_frames) - 1;
  while fi >= 0 {
    let fr = vec.get(__defer_frames, fi);
    if fr.lambda == lambda_depth
       and (mode == 0 or fr.loop >= loop_depth)
       and vec.len(fr.items) > 0 {
      return 1
    };
    fi = fi - 1
  };
  0
};

let __defer_emit = lmb (let lambda_depth<int>, let loop_depth<int>, let mode<int>, let out<vec<Node>>)<null> {
  var fi = vec.len(__defer_frames) - 1;
  while fi >= 0 {
    let fr = vec.get(__defer_frames, fi);
    if fr.lambda == lambda_depth and (mode == 0 or fr.loop >= loop_depth) {
      var k = vec.len(fr.items) - 1;
      while k >= 0 {
        let ex = vec.get(fr.items, k);
        let es = record[ k: ast.K_EXPR_STMT, line: ex.line, col: ex.col,
                         expr: ex, semi: 1 ];
        vec.push(out, es);
        k = k - 1
      }
    };
    fi = fi - 1
  };
  null
};

;; ═══════════════════════════════════════════════════════════════════════
;; 块与语句
;; ═══════════════════════════════════════════════════════════════════════

;; `{ statement* }`，自己开一层作用域。
let __parse_block = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<record[k:int, line:int, col:int, body:arr<Node>]> {
  let tok = __expect_text(st, "{");
  __enter_nesting(st);
  __push_scope(st);
  let body = __parse_statements(st, tok);
  __expect_text(st, "}");
  __pop_scope(st);
  __leave_nesting(st);
  __block(tok, body)
};

;; 同上，但**不**开作用域：给 for 循环体与 lmb 函数体用——它们的局部名
;; 与循环变量/形参共用一个块（09 §5.8、§2）。
let __parse_block_no_scope = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<record[k:int, line:int, col:int, body:arr<Node>]> {
  let tok = __expect_text(st, "{");
  __enter_nesting(st);
  let body = __parse_statements(st, tok);
  __expect_text(st, "}");
  __leave_nesting(st);
  __block(tok, body)
};

;; 块里的语句序列；遇到 `}` 停（不消费 `}`）。EOF 说明块没闭合，
;; 错误位置指向开头的 `{`（stage0 一样）。
let __parse_statements = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>,  let open_tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<arr<Node>> {
  let frame<record[items:vec<Node>, lambda:int, loop:int]> = record[ items: vec.new(), lambda: st.lambda_depth, loop: st.loop_depth ];
  vec.push(__defer_frames, frame);
  let body = vec.new();
  while __at_text(st, "}") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error_at(st, "unterminated block", open_tok)
    };
    let stmt = __parse_statement(st, 0);
    if stmt is not null {
      var handled = 0;
      if stmt.k == ast.K_RETURN {
        let ret = stmt;
        if __defer_any(st.lambda_depth, st.loop_depth, 0) == 1 {
          handled = 1;
          let rv = ret.value;
          if rv is null {
            __defer_emit(st.lambda_depth, st.loop_depth, 0, body);
            vec.push(body, ret)
          } else {
            let tmpname = string.format("__defer_ret_{}_{}", [ret.line, ret.col]);
            let decl = record[ k: ast.K_LET, line: ret.line, col: ret.col,
                               name: tmpname, value: rv, types: null ];
            vec.push(body, decl);
            __defer_emit(st.lambda_depth, st.loop_depth, 0, body);
            let sym = record[ k: ast.K_SYM, line: ret.line, col: ret.col,
                              name: tmpname ];
            let ret2 = record[ k: ast.K_RETURN, line: ret.line, col: ret.col,
                               value: sym ];
            vec.push(body, ret2)
          }
        }
      } else if stmt.k == ast.K_BREAK or stmt.k == ast.K_CONTINUE {
        if __defer_any(st.lambda_depth, st.loop_depth, 1) == 1 {
          handled = 1;
          __defer_emit(st.lambda_depth, st.loop_depth, 1, body);
          vec.push(body, stmt)
        }
      };
      if handled == 0 { vec.push(body, stmt) }
    }
  };
  let fi = vec.len(__defer_frames) - 1;
  let cur_frame = vec.get(__defer_frames, fi);
  vec.pop(__defer_frames);
  let nitems = vec.len(cur_frame.items);
  if nitems > 0 {
    let nbody = vec.len(body);
    var skip_end = 0;
    if nbody > 0 {
      let last = vec.get(body, nbody - 1);
      if last.k == ast.K_RETURN or last.k == ast.K_BREAK
         or last.k == ast.K_CONTINUE {
        skip_end = 1
      }
    };
    if skip_end == 0 {
      if nbody > 0 {
        let last = vec.get(body, nbody - 1);
        if last.k == ast.K_EXPR_STMT and last.semi == 0 {
          let es = last;
          let tmpname = string.format("__defer_tail_{}_{}", [es.line, es.col]);
          vec.pop(body);
          let decl = record[ k: ast.K_LET, line: es.line, col: es.col,
                             name: tmpname, value: es.expr, types: null ];
          vec.push(body, decl);
          let tmpfr = vec.new();
          var di = nitems - 1;
          while di >= 0 {
            let ex = vec.get(cur_frame.items, di);
            let ds = record[ k: ast.K_EXPR_STMT, line: ex.line, col: ex.col,
                             expr: ex, semi: 1 ];
            vec.push(tmpfr, ds);
            di = di - 1
          };
          var ti = 0;
          while ti < vec.len(tmpfr) {
            vec.push(body, vec.get(tmpfr, ti));
            ti = ti + 1
          };
          let sym = record[ k: ast.K_SYM, line: es.line, col: es.col,
                            name: tmpname ];
          let tail = record[ k: ast.K_EXPR_STMT, line: es.line, col: es.col,
                             expr: sym, semi: 0 ];
          vec.push(body, tail)
        } else {
          var di = nitems - 1;
          while di >= 0 {
            let ex = vec.get(cur_frame.items, di);
            let ds = record[ k: ast.K_EXPR_STMT, line: ex.line, col: ex.col,
                             expr: ex, semi: 1 ];
            vec.push(body, ds);
            di = di - 1
          }
        }
      } else {
        var di = nitems - 1;
        while di >= 0 {
          let ex = vec.get(cur_frame.items, di);
          let ds = record[ k: ast.K_EXPR_STMT, line: ex.line, col: ex.col,
                           expr: ex, semi: 1 ];
          vec.push(body, ds);
          di = di - 1
        }
      }
    }
  };
  vec.to_array(body)
};

;; 一条语句。返回 null 表示"被消费掉但没有 AST 节点"（export/c_header/
;; c_link），调用方据此决定要不要收。
let __parse_statement = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let top_level<int>)<Node?> {
  let tok = __peek(st, 0);
  var kw = 0;
  if tok.kind == lexer.TK_IDENT { kw = __kw_id(tok.text) };

  if kw == 2 { return __parse_binding(st, "let", top_level) };
  if kw == 3 { return __parse_binding(st, "var", top_level) };
  if kw == 4 { return __parse_return(st) };
  if kw == 5 { return __parse_break_continue(st, 0) };
  if kw == 6 { return __parse_break_continue(st, 1) };
  if kw == 31 {
    __advance(st);
    let expr = __parse_expr(st);
    __expect_text_as(st, ";", "';' after defer expression");
    if vec.len(__defer_frames) == 0 {
      __error_at(st, "defer is only allowed inside a block", tok)
    };
    let fi = vec.len(__defer_frames) - 1;
    let fr = vec.get(__defer_frames, fi);
    vec.push(fr.items, expr);
    return null
  };

  ;; 模块声明只在顶层；嵌套位置出现是好读的编译错误，不是"表达式"。
  if kw == 20 or kw == 21 or kw == 22 {
    if top_level == 0 {
      __error_at(st, string.format("'{}' is only allowed at top level",
                                   [tok.text]), tok)
    };
    return __parse_module_directive(st)
  };
  if kw == 30 {
    if top_level == 0 {
      __error_at(st, "'enum' is only allowed at top level", tok)
    };
    return __parse_enum(st)
  };

  ;; 其余：表达式语句，或 `target = value` 赋值。
  let expr = __parse_expr(st);
  if __at_text(st, "=") == 1 {
    __advance(st);
    __check_assign_target(st, expr);
    let value = __parse_expr(st);
    __eat_text(st, ";");         ;; 赋值语句的分号可省（例子里有省略写法）
    return __assign(tok, expr, value)
  };

  var semi = 0;
  if __eat_text(st, ";") is not null { semi = 1 };
  __expr_stmt(tok, expr, semi)
};

let __is_declared_val = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let name<str>)<int> {
  var i = vec.len(st.scopes) - 1;
  while i >= 0 {
    if map.has(vec.get(st.scopes, i), name) == 1 { return 1 };
    i = i - 1
  };
  0
};

let __looks_like_type_rhs = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let start_pos<int>)<int> {
  let n = array.len(st.tokens);
  if start_pos >= n { return 0 };
  let t = array.at(st.tokens, start_pos);
  if t.text == "<" { return 1 };
  if t.kind != lexer.TK_IDENT { return 0 };
  let nm = t.text;
  if nm == "record" {
    if start_pos + 1 >= n or array.at(st.tokens, start_pos + 1).text != "[" { return 0 };
    if start_pos + 2 < n and array.at(st.tokens, start_pos + 2).text == "]" { return 0 };
    let c = __scan_cursor(st.tokens, start_pos);
    if __scan_type(c) == 1 and __cur_text(c) == ";" { return 1 };
    return 0
  };
  var is_ty_kw = 0;
  if nm == "int" or nm == "float" or nm == "str" or nm == "null" or nm == "handle"
     or nm == "fn" or nm == "arr" or nm == "vec" or nm == "map" or nm == "Option"
     or nm == "Result" {
    is_ty_kw = 1
  } else if map.has(__type_names, nm) == 1 {
    is_ty_kw = 1
  } else if array.len(nm) > 0 {
    let b0 = string.byte_at(nm, 0);
    if b0 >= 65 and b0 <= 90 and __is_declared_val(st, nm) == 0 {
      is_ty_kw = 1
    }
  };
  if is_ty_kw == 0 { return 0 };
  let c = __scan_cursor(st.tokens, start_pos);
  if __scan_type(c) == 1 and __cur_text(c) == ";" { return 1 };
  0
};

let __eat_meta_tag = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let meta<str>)<null> {
  if meta != "" {
    __expect_text(st, "<");
    __expect_text(st, meta);
    __expect_gt(st)
  };
  null
};

let __parse_trait_decl = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let name<str>, let meta<str>)<Node> {
  var params<arr<str>> = [];
  if __at_text(st, "<") == 1 {
    let gp = __parse_generic_params(st);
    params = gp.names
  };
  __eat_meta_tag(st, meta);
  __expect_text(st, "=");
  __advance(st);
  __expect_text(st, "[");
  let methods<vec<record[name:str, type:NodeType, line:int, col:int]>> = vec.new();
  while __at_text(st, "]") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error(st, "unterminated trait declaration")
    };
    let mtok = __expect_name(st, "a trait method name");
    __expect_text(st, ":");
    let mty = __parse_type(st);
    vec.push(methods, record[ name: mtok.text, type: mty, line: mtok.line, col: mtok.col ]);
    if __eat_text(st, ",") is null { break }
  };
  __expect_text(st, "]");
  __expect_text_as(st, ";", "';' after trait declaration");
  map.put(__trait_names, name, 1);
  record[ k: ast.K_TRAIT_DECL, line: tok.line, col: tok.col,
          name: name, params: params, methods: vec.to_array(methods) ]
};

let __impl_parse_target = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let params<vec<str>>, let pbounds<vec<arr<str>>>)<NodeType> {
  let tok = __peek(st, 0);
  if tok.kind != lexer.TK_IDENT {
    __error(st, "expected a type")
  };
  let name = tok.text;
  __advance(st);
  if __is_type_builtin(name) == 1 {
    return __type_node(name, [], [], 0)
  };
  if __at_text(st, "<") == 1 {
    __advance(st);
    let args<vec<NodeType>> = vec.new();
    var done = 0;
    while done == 0 {
      vec.push(args, __impl_parse_target(st, params, pbounds));
      if __eat_text(st, ",") is null {
        __expect_gt(st);
        done = 1
      }
    };
    return __type_node(name, vec.to_array(args), [], 0)
  };
  if __eat_text(st, ":") is not null {
    let bvec<vec<str>> = vec.new();
    var bdone = 0;
    while bdone == 0 {
      let bt = __expect_name(st, "a trait bound name");
      vec.push(bvec, bt.text);
      if __eat_text(st, "+") is null {
        bdone = 1
      }
    };
    vec.push(params, name);
    vec.push(pbounds, vec.to_array(bvec));
    return __type_node(name, [], [], 0)
  };
  __type_node(name, [], [], 0)
};

let __parse_impl_decl = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let trait_name<str>, let meta<str>)<Node> {
  __expect_text(st, "<");
  let t_params<vec<str>> = vec.new();
  let t_bounds<vec<arr<str>>> = vec.new();
  let target = __impl_parse_target(st, t_params, t_bounds);
  let targs<vec<NodeType>> = vec.new();
  while __eat_text(st, ",") is not null {
    vec.push(targs, __parse_type(st))
  };
  __expect_gt(st);
  __eat_meta_tag(st, meta);
  __expect_text(st, "=");
  let rtok = __advance(st);
  if rtok.text != "impl" {
    __error_at(st, "expected 'impl' for trait implementation", rtok)
  };
  __expect_text(st, "[");
  let methods<vec<record[name:str, value:Node, line:int, col:int]>> = vec.new();
  while __at_text(st, "]") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error(st, "unterminated trait implementation")
    };
    let mtok = __expect_name(st, "a method name");
    __expect_text(st, ":");
    let val = __parse_expr(st);
    vec.push(methods, record[ name: mtok.text, value: val, line: mtok.line, col: mtok.col ]);
    if __eat_text(st, ",") is null { break }
  };
  __expect_text(st, "]");
  __expect_text_as(st, ";", "';' after trait implementation");
  record[ k: ast.K_IMPL_DECL, line: tok.line, col: tok.col,
          trait_name: trait_name, target: target, trait_args: vec.to_array(targs),
          target_params: vec.to_array(t_params), target_bounds: vec.to_array(t_bounds),
          methods: vec.to_array(methods) ]
};

let __parse_cohesive_record = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let name<str>, let meta<str>)<Node> {
  var params<arr<str>> = [];
  var param_bounds<arr<arr<NodeType>>> = [];
  if __at_text(st, "<") == 1 {
    let gp = __parse_generic_params(st);
    params = gp.names;
    param_bounds = gp.bounds
  };
  __eat_meta_tag(st, meta);
  __expect_text_as(st, "=", "'=' after type alias name");
  __expect_text(st, "record");
  __expect_text(st, "[");
  let fields<vec<record[name:str, type:NodeType]>> = vec.new();
  let seen_fields<map<str,int>> = map.new();
  let inh_methods<vec<record[name:str, value:Node, line:int, col:int]>> = vec.new();
  let seen_methods<map<str,int>> = map.new();
  let trait_impls<vec<Node>> = vec.new();
  let target_args<vec<NodeType>> = vec.new();
  var pi = 0;
  while pi < array.len(params) {
    vec.push(target_args, __type_node(array.at(params, pi), [], [], 0));
    pi = pi + 1
  };
  let target_ty = __type_node(name, vec.to_array(target_args), [], 0);
  while __at_text(st, "]") == 0 {
    if __peek(st, 0).kind == lexer.TK_EOF {
      __error(st, "unterminated record declaration")
    };
    let etok = __expect_name(st, "a record field, method, or trait name");
    if __at_text(st, "<") == 1 {
      ;; Generic trait impl inside record: Trait<Arg1, ...>: impl[ ... ]
      __advance(st);
      let tr_args<vec<NodeType>> = vec.new();
      var gdone = 0;
      while gdone == 0 {
        vec.push(tr_args, __parse_type(st));
        if __eat_text(st, ",") is null {
          __expect_gt(st);
          gdone = 1
        }
      };
      __expect_text(st, ":");
      let itok = __advance(st);
      if itok.text != "impl" {
        __error_at(st, "expected 'impl' for trait implementation inside record", itok)
      };
      __expect_text(st, "[");
      let tms<vec<record[name:str, value:Node, line:int, col:int]>> = vec.new();
      while __at_text(st, "]") == 0 {
        if __peek(st, 0).kind == lexer.TK_EOF {
          __error(st, "unterminated trait implementation")
        };
        let mtok = __expect_name(st, "a method name");
        __expect_text(st, ":");
        let mval = __parse_expr(st);
        vec.push(tms, record[ name: mtok.text, value: mval, line: mtok.line, col: mtok.col ]);
        if __eat_text(st, ",") is null { break }
      };
      __expect_text(st, "]");
      vec.push(trait_impls, record[
        k: ast.K_IMPL_DECL, line: etok.line, col: etok.col,
        trait_name: etok.text, target: target_ty, trait_args: vec.to_array(tr_args),
        target_params: [], target_bounds: [], methods: vec.to_array(tms)
      ])
    } else {
      __expect_text(st, ":");
      let v0 = __peek(st, 0);
      if v0.text == "impl" and __peek(st, 1).text == "[" {
        ;; Trait impl inside record: Trait: impl[ ... ]
        __advance(st);
        __expect_text(st, "[");
        let tms<vec<record[name:str, value:Node, line:int, col:int]>> = vec.new();
        while __at_text(st, "]") == 0 {
          if __peek(st, 0).kind == lexer.TK_EOF {
            __error(st, "unterminated trait implementation")
          };
          let mtok = __expect_name(st, "a method name");
          __expect_text(st, ":");
          let mval = __parse_expr(st);
          vec.push(tms, record[ name: mtok.text, value: mval, line: mtok.line, col: mtok.col ]);
          if __eat_text(st, ",") is null { break }
        };
        __expect_text(st, "]");
        vec.push(trait_impls, record[
          k: ast.K_IMPL_DECL, line: etok.line, col: etok.col,
          trait_name: etok.text, target: target_ty, trait_args: [],
          target_params: [], target_bounds: [], methods: vec.to_array(tms)
        ])
      } else if v0.kind == lexer.TK_IDENT and v0.text == "lmb" {
        ;; Inherent method / associated function: method: lmb ...
        if map.has(seen_methods, etok.text) == 1 {
          __error_at(st, string.format("duplicate method '{}' in record '{}'", [etok.text, name]), etok)
        };
        if map.has(seen_fields, etok.text) == 1 {
          __error_at(st, string.format("method '{}' conflicts with field of same name in record '{}'", [etok.text, name]), etok)
        };
        map.put(seen_methods, etok.text, 1);
        let mval = __parse_expr(st);
        vec.push(inh_methods, record[ name: etok.text, value: mval, line: etok.line, col: etok.col ])
      } else {
        ;; Data field: field: Type
        if map.has(seen_fields, etok.text) == 1 {
          __error_at(st, string.format("duplicate field '{}' in record '{}'", [etok.text, name]), etok)
        };
        if map.has(seen_methods, etok.text) == 1 {
          __error_at(st, string.format("field '{}' conflicts with method of same name in record '{}'", [etok.text, name]), etok)
        };
        map.put(seen_fields, etok.text, 1);
        let ft = __parse_type(st);
        vec.push(fields, record[ name: etok.text, type: ft ])
      }
    };
    if __eat_text(st, ",") is null { break }
  };
  __expect_text(st, "]");
  __expect_text_as(st, ";", "';' after record declaration");
  if vec.len(inh_methods) > 0 {
    vec.push(__extra_stmts, record[
      k: ast.K_IMPL_DECL, line: tok.line, col: tok.col,
      trait_name: "__inherent", target: target_ty, trait_args: [],
      target_params: [], target_bounds: [], methods: vec.to_array(inh_methods)
    ])
  };
  var ti = 0;
  while ti < vec.len(trait_impls) {
    vec.push(__extra_stmts, vec.get(trait_impls, ti));
    ti = ti + 1
  };
  map.put(__type_names, name, 1);
  let rec_ty = __type_node("record", [], vec.to_array(fields), 0);
  record[ k: ast.K_TYPE_ALIAS, line: tok.line, col: tok.col,
          name: name, params: params, type: rec_ty, is_new: 0,
          param_bounds: param_bounds ]
};

let __parse_let_type_alias = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let name<str>, let meta<str>)<Node> {
  var params<arr<str>> = [];
  var param_bounds<arr<arr<NodeType>>> = [];
  if __at_text(st, "<") == 1 {
    let gp = __parse_generic_params(st);
    params = gp.names;
    param_bounds = gp.bounds
  };
  __eat_meta_tag(st, meta);
  __expect_text_as(st, "=", "'=' after type alias name");
  var ty<NodeType> = __type_node("int", [], [], 0);
  if __at_text(st, "<") == 1 {
    let ts = __parse_typeset(st);
    ty = __type_node("__typeset", ts, [], 0)
  } else {
    ty = __parse_type(st)
  };
  __expect_text_as(st, ";", "';' after type alias");
  map.put(__type_names, name, 1);
  record[ k: ast.K_TYPE_ALIAS, line: tok.line, col: tok.col,
          name: name, params: params, type: ty, is_new: 0,
          param_bounds: param_bounds ]
};

;; `enum Name { Variant = tag { field: Type, ... }, ... }`
let __parse_enum = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  let name_tok = __expect_name(st, "an enum name");
  map.put(__type_names, name_tok.text, 1);
  var params<arr<str>> = [];
  var param_bounds<arr<arr<NodeType>>> = [];
  if __at_text(st, "<") == 1 {
    let gp = __parse_generic_params(st);
    params = gp.names;
    param_bounds = gp.bounds
  };
  __expect_text_as(st, "[", "'[' after enum name");
  let variants = vec.new();
  var next_tag = 0;
  var done = 0;
  while done == 0 {
    if __eat_text(st, "]") is not null {
      done = 1
    } else {
      let vtok = __expect_name(st, "a variant name");
      var tag = next_tag;
      if __eat_text(st, "=") is not null {
        let ntok = __peek(st, 0);
        if ntok.kind != lexer.TK_INT or ntok.big != 0 {
          __error_at(st, "expected an integer enum tag", ntok)
        };
        __advance(st);
        tag = ntok.ival
      };
      next_tag = tag + 1;
      __expect_text_as(st, "[", "'[' after enum variant tag");
      let fields = vec.new();
      var fdone = 0;
      while fdone == 0 {
        if __eat_text(st, "]") is not null {
          fdone = 1
        } else {
          let fname = __expect_name(st, "a variant field name");
          __expect_text_as(st, ":", "':' after field name");
          let ft = __parse_type(st);
          vec.push(fields, record[ name: fname.text, type: ft ]);
          if __eat_text(st, ",") is null {
            __expect_text(st, "]");
            fdone = 1
          }
        }
      };
      vec.push(variants, record[ name: vtok.text, tag: tag,
                                 fields: vec.to_array(fields),
                                 line: vtok.line, col: vtok.col ]);
      if __eat_text(st, ",") is null {
        __expect_text(st, "]");
        done = 1
      }
    }
  };
  record[ k: ast.K_ENUM_DECL, line: tok.line, col: tok.col,
          name: name_tok.text, variants: vec.to_array(variants),
          params: params, param_bounds: param_bounds ]
};

;; `let NAME = expr;` / `var NAME = expr;`
let __parse_binding = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let mode<str>, let top_level<int>)<Node> {
  let tok = __advance(st);
  let name_tok = __expect_binding_name(st, "a binding name");
  if name_tok.text == "_" {
    if mode != "let" {
      __error_at(st, "'_' discard binding cannot be mutable; use 'let _ = ...;'", name_tok)
    };
    if __peek(st, 0).text == "<" and __peek(st, 1).kind == lexer.TK_IDENT
       and __peek(st, 2).text == ">" {
      let dm = __peek(st, 1).text;
      if dm == "type" or dm == "trait" or dm == "impl" {
        __error_at(st, string.format("'_' cannot be used as a '{}' declaration name", [dm]), __peek(st, 1))
      }
    };
    let dtypes = __parse_optional_typeset(st);
    __expect_text(st, "=");
    let dsaved = st.import_ok;
    st.import_ok = 0;
    if top_level == 1 { st.import_ok = 1 };
    let dval = __parse_expr(st);
    st.import_ok = dsaved;
    __expect_text_as(st, ";", "';' after binding");
    let dname = string.format("__wild_b_{}_{}_{}", [name_tok.line, name_tok.col, st.pos]);
    return __let(tok, dname, dval, dtypes)
  };
  ;; 1) 检查显式声明期元标注：<type> / <trait> / <impl>（无首字母大写限制，仅允许顶层 let）
  if __peek(st, 0).text == "<" and __peek(st, 1).kind == lexer.TK_IDENT
     and __peek(st, 2).text == ">" {
    let m0 = __peek(st, 1).text;
    if m0 == "type" or m0 == "trait" or m0 == "impl" {
      if top_level != 1 or mode != "let" {
        __error_at(st, string.format("meta-annotation '<{}>' is only allowed on top-level 'let' declarations", [m0]), __peek(st, 1))
      };
      let mtok = __peek(st, 1);
      __advance(st);
      __advance(st);
      __expect_gt(st);
      if __peek(st, 0).text != "=" {
        __error_at(st, string.format("expected '=' after '<{}>'", [m0]), __peek(st, 0))
      };
      if m0 == "type" {
        if __peek(st, 1).kind == lexer.TK_IDENT and __peek(st, 1).text == "record"
           and __peek(st, 2).text == "[" {
          return __parse_cohesive_record(st, tok, name_tok.text, "")
        };
        if __peek(st, 1).kind == lexer.TK_IDENT
           and (__peek(st, 1).text == "trait" or __peek(st, 1).text == "impl")
           and __peek(st, 2).text == "[" {
          __error_at(st, string.format("meta-annotation '<type>' cannot declare a '{}'", [__peek(st, 1).text]), __peek(st, 1))
        };
        if __looks_like_type_rhs(st, st.pos + 1) == 1 {
          return __parse_let_type_alias(st, tok, name_tok.text, "")
        };
        __error_at(st, "expected a type expression after '<type>'", __peek(st, 1))
      } else if m0 == "trait" {
        if __peek(st, 1).kind == lexer.TK_IDENT and __peek(st, 1).text == "trait"
           and __peek(st, 2).text == "[" {
          return __parse_trait_decl(st, tok, name_tok.text, "")
        };
        __error_at(st, "expected 'trait[...]' after '<trait>'", __peek(st, 1))
      } else {
        __error_at(st, "'<impl>' requires a trait target like 'let show<point><impl> = impl[...];'", mtok)
      }
    }
  };
  ;; 2) 检查带泛型/目标参数列表后的显式元标注：<...><type|trait|impl> = ...
  if __peek(st, 0).text == "<" {
    let cm = __scan_cursor(st.tokens, st.pos);
    var gdm = 0;
    let tnm_len = array.len(st.tokens);
    var found_end = 0;
    while cm.pos < tnm_len {
      let ttm = array.at(st.tokens, cm.pos).text;
      if ttm == "<" { gdm = gdm + 1 }
      else if ttm == ">" {
        gdm = gdm - 1;
        if gdm == 0 { cm.pos = cm.pos + 1; found_end = 1; break }
      } else if ttm == ">>" {
        gdm = gdm - 2;
        if gdm <= 0 { cm.pos = cm.pos + 1; found_end = 1; break }
      };
      cm.pos = cm.pos + 1
    };
    if found_end == 1 and cm.pos + 3 < tnm_len
       and array.at(st.tokens, cm.pos).text == "<"
       and array.at(st.tokens, cm.pos + 1).kind == lexer.TK_IDENT
       and array.at(st.tokens, cm.pos + 2).text == ">" {
      let mk = array.at(st.tokens, cm.pos + 1).text;
      if mk == "type" or mk == "trait" or mk == "impl" {
        if top_level != 1 or mode != "let" {
          __error_at(st, string.format("meta-annotation '<{}>' is only allowed on top-level 'let' declarations", [mk]), array.at(st.tokens, cm.pos + 1))
        };
        if array.at(st.tokens, cm.pos + 3).text != "=" {
          __error_at(st, string.format("expected '=' after '<{}>'", [mk]), array.at(st.tokens, cm.pos + 3))
        };
        let mrhs = cm.pos + 4;
        if mk == "type" {
          if mrhs + 1 < tnm_len and array.at(st.tokens, mrhs).kind == lexer.TK_IDENT
             and array.at(st.tokens, mrhs).text == "record"
             and array.at(st.tokens, mrhs + 1).text == "[" {
            return __parse_cohesive_record(st, tok, name_tok.text, "type")
          };
          if mrhs + 1 < tnm_len and array.at(st.tokens, mrhs).kind == lexer.TK_IDENT
             and (array.at(st.tokens, mrhs).text == "trait" or array.at(st.tokens, mrhs).text == "impl")
             and array.at(st.tokens, mrhs + 1).text == "[" {
            __error_at(st, string.format("meta-annotation '<type>' cannot declare a '{}'", [array.at(st.tokens, mrhs).text]), array.at(st.tokens, mrhs))
          };
          if __looks_like_type_rhs(st, mrhs) == 1 {
            return __parse_let_type_alias(st, tok, name_tok.text, "type")
          };
          __error_at(st, "expected a type expression after '<type>'", array.at(st.tokens, mrhs))
        } else if mk == "trait" {
          if mrhs + 1 < tnm_len and array.at(st.tokens, mrhs).kind == lexer.TK_IDENT
             and array.at(st.tokens, mrhs).text == "trait"
             and array.at(st.tokens, mrhs + 1).text == "[" {
            return __parse_trait_decl(st, tok, name_tok.text, "trait")
          };
          __error_at(st, "expected 'trait[...]' after '<trait>'", array.at(st.tokens, mrhs))
        } else {
          if mrhs + 1 < tnm_len and array.at(st.tokens, mrhs).text == "impl"
             and array.at(st.tokens, mrhs + 1).text == "[" {
            return __parse_impl_decl(st, tok, name_tok.text, "impl")
          };
          __error_at(st, "expected 'impl[...]' after '<impl>'", array.at(st.tokens, mrhs))
        }
      }
    }
  };
  ;; 3) 不区分大小写、不做大写类型猜测：
  ;;    - 类型声明（record / alias / type set）必须显式使用 <type> 元标注；
  ;;    - 右侧为 trait[...] 或 impl[...] 时可省略 <trait> / <impl>（语法无歧义）。
  if top_level == 1 and mode == "let" and array.len(name_tok.text) > 0 {
    if __peek(st, 0).text == "=" {
      if __peek(st, 1).kind == lexer.TK_IDENT and __peek(st, 1).text == "trait"
         and __peek(st, 2).text == "[" {
        return __parse_trait_decl(st, tok, name_tok.text, "")
      }
    } else if __peek(st, 0).text == "<" {
      let c = __scan_cursor(st.tokens, st.pos);
      var scanned = 0;
      if __scan_type_list(c) == 1 and __cur_text(c) == "=" {
        scanned = 1
      } else {
        let c2 = __scan_cursor(st.tokens, st.pos);
        var gd = 0;
        let tn = array.len(st.tokens);
        while c2.pos < tn {
          let tt = array.at(st.tokens, c2.pos).text;
          if tt == "<" { gd = gd + 1 }
          else if tt == ">" {
            gd = gd - 1;
            if gd == 0 { c2.pos = c2.pos + 1; break }
          } else if tt == ">>" {
            gd = gd - 2;
            if gd <= 0 { c2.pos = c2.pos + 1; break }
          };
          c2.pos = c2.pos + 1
        };
        if c2.pos < tn and array.at(st.tokens, c2.pos).text == "=" {
          c.pos = c2.pos;
          scanned = 1
        }
      };
      if scanned == 1 {
        let rhs_pos = c.pos + 1;
        if rhs_pos + 1 < array.len(st.tokens)
           and array.at(st.tokens, rhs_pos).kind == lexer.TK_IDENT
           and array.at(st.tokens, rhs_pos).text == "trait"
           and array.at(st.tokens, rhs_pos + 1).text == "[" {
          return __parse_trait_decl(st, tok, name_tok.text, "")
        };
        if rhs_pos + 1 < array.len(st.tokens)
           and array.at(st.tokens, rhs_pos).kind == lexer.TK_IDENT
           and array.at(st.tokens, rhs_pos).text == "record"
           and array.at(st.tokens, rhs_pos + 1).text == "[" {
          if map.has(__trait_names, name_tok.text) == 1 {
            __error_at(st, "trait implementation must use 'impl[...]', not 'record[...]'", array.at(st.tokens, rhs_pos))
          }
        };
        if rhs_pos + 1 < array.len(st.tokens)
           and array.at(st.tokens, rhs_pos).text == "impl"
           and array.at(st.tokens, rhs_pos + 1).text == "[" {
          return __parse_impl_decl(st, tok, name_tok.text, "")
        }
      }
    }
  };
  __declare(st, name_tok.text, name_tok.line, name_tok.col);
  let types = __parse_optional_typeset(st);

  __expect_text(st, "=");
  ;; 顶层 let 的整个右侧才允许 import；lambda 体里会被重置为 0。
  let saved = st.import_ok;
  st.import_ok = 0;
  if top_level == 1 and mode == "let" { st.import_ok = 1 };
  let value = __parse_expr(st);
  st.import_ok = saved;
  __expect_text_as(st, ";", "';' after binding");
  if mode == "let" { return __let(tok, name_tok.text, value, types) };
  __var(tok, name_tok.text, value, types)
};

let __parse_return = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node> {
  let tok = __advance(st);
  if st.lambda_depth <= 0 {
    __error_at(st, "return outside function", tok)
  };
  ;; 没有返回值的写法：return; / return 后面直接 } 或文件尾。
  let value = __parse_return_value(st);
  ;;
  ;;
  ;;
  ;;
  ;;
  ;;
  ;;
  __eat_text(st, ";");
  __return(tok, value)
};

let __parse_break_continue = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let is_continue<int>)<Node> {
  let tok = __advance(st);
  if st.loop_depth <= 0 {
    __error_at(st, string.format("{} outside loop", [tok.text]), tok)
  };
  __eat_text(st, ";");
  if is_continue == 1 { return __continue(tok) };
  __break(tok)
};

;; 消费 export / c_header / c_link，但不产生 AST 节点（04 §2.2）。
;; 真正的校验在扫描期：export 名必须在顶层绑定过、每模块恰好一条；
;; c_header / c_link 收集成集合。这里只保证语法被正确跳过。
let __parse_module_directive = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<null> {
  let tok = __advance(st);
  if tok.text == "export" {
    var looping = 1;
    while looping == 1 {
      if __peek(st, 0).kind == lexer.TK_IDENT {
        __expect_name(st, "an exported name")
      } else {
        __error(st, string.format("expected a name in export, got {}",
                                  [__describe(__peek(st, 0))]))
      };
      if __eat_text(st, ",") is not null {
        if __at_text(st, ";") == 1 {
          looping = 0        ;; 允许末尾逗号：export a, b,;
        }
      } else {
        looping = 0
      }
    };
    __expect_text_as(st, ";", "';' after export")
  } else {
    __expect_kind(st, lexer.TK_STR, "a string literal");
    __expect_text_as(st, ";", string.format("';' after {}", [tok.text]))
  };
  null
};

;; 赋值目标必须是 `名字 ('.' 名字 | '[' expr ']')*`（00 §3 的 lvalue）。
;; 链必须从名字出发，也**不能以调用结尾**：`f().x = 1` 不合法。
let __check_assign_target = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let target<Node>)<null> {
  let k = target.k;
  if k != ast.K_SYM and k != ast.K_FIELD and k != ast.K_INDEX {
    __error(st, "cannot assign to this expression")
  };
  var node = target;
  var done = 0;
  while done == 0 {
    if node.k == ast.K_FIELD or node.k == ast.K_INDEX {
      node = node.recv
    } else {
      done = 1
    }
  };
  if node.k != ast.K_SYM {
    __error(st, "assignment target must start with a name")
  };
  null
};

;; ═══════════════════════════════════════════════════════════════════════
;; 模块入口与整数越界检查
;; ═══════════════════════════════════════════════════════════════════════

;; 把仍然越界的 Int 报出来（stage0 的 _check_int_literals）。
;; 节点在解析期按源码顺序登记在 st.ints 里（与 AST 前序遍历中 Int 叶子的
;; 顺序一致：所有节点构造函数的字段顺序 = 源码顺序）；big 的三种状态见
;; lexer.mud 文件头：0 正常、1 正好 2^63、2 已越界。折掉的负号字面量在
;; __parse_unary 里已把旧节点 big 清 0。
let __check_int_literals = lmb (let file<str>, let ints<arr<record[k:int, line:int, col:int, val:int, big:int]>>)<null> {
  var i = 0;
  while i < array.len(ints) {
    let node = array.at(ints, i);
    if node.big != 0 {
      diag.error_at(file, node.line, node.col,
                    "integer literal out of range")
    };
    i = i + 1
  };
  null
};

;; 04 §3：parser.parse(tokens, filename) -> 单个模块的 AST。
let __import_alias = lmb (let mod_path<str>)<str> {
  var s = mod_path;
  var last = -1;
  var pi = 0;
  let pn = array.len(s);
  while pi < pn {
    let ch = array.at(s, pi);
    if ch == 47 or ch == 92 { last = pi };
    pi = pi + 1
  };
  if last >= 0 { s = array.slice(s, last + 1, pn) };
  s
};

let __scan_ufcs = lmb (let tokens<arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>>)<null> {
  map.clear(__ufcs_names);
  map.clear(__ufcs_modules);
  map.put(__ufcs_modules, "__nb_flow", 1);
  map.clear(__type_ret_kind);
  var depth = 0;
  var i = 0;
  let n = array.len(tokens);
  while i < n {
    let tok = array.at(tokens, i);
    if tok.kind == lexer.TK_PUNCT and (tok.text == "(" or tok.text == "[" or tok.text == "{") {
      depth = depth + 1;
      i = i + 1
    } else if tok.kind == lexer.TK_PUNCT and (tok.text == ")" or tok.text == "]" or tok.text == "}") {
      if depth > 0 { depth = depth - 1 };
      i = i + 1
    } else {
      if tok.kind == lexer.TK_IDENT
         and (tok.text == "let" or tok.text == "var")
         and i + 1 < n and array.at(tokens, i + 1).kind == lexer.TK_IDENT {
        let nm = array.at(tokens, i + 1).text;
        map.put(__ufcs_names, nm, 1);
        if i + 4 < n and array.at(tokens, i + 2).text == "="
           and array.at(tokens, i + 3).text == "import"
           and array.at(tokens, i + 4).text == "(" {
          map.put(__ufcs_modules, nm, 1)
        }
      } else if depth == 0 and tok.kind == lexer.TK_IDENT and tok.text == "import" {
        if i + 1 < n and array.at(tokens, i + 1).kind == lexer.TK_STR {
          let an = __import_alias(array.at(tokens, i + 1).sval);
          map.put(__ufcs_names, an, 1);
          map.put(__ufcs_modules, an, 1)
        } else if i + 3 < n and array.at(tokens, i + 1).kind == lexer.TK_IDENT
                  and array.at(tokens, i + 2).text == ":"
                  and array.at(tokens, i + 3).kind == lexer.TK_STR {
          let an = array.at(tokens, i + 1).text;
          map.put(__ufcs_names, an, 1);
          map.put(__ufcs_modules, an, 1)
        } else if i + 1 < n and array.at(tokens, i + 1).text == "[" {
          var j = i + 2;
          while j < n and array.at(tokens, j).text != "]" {
            let ct = array.at(tokens, j);
            if ct.kind == lexer.TK_STR {
              let an = __import_alias(ct.sval);
              map.put(__ufcs_names, an, 1);
              map.put(__ufcs_modules, an, 1);
              j = j + 1
            } else if ct.kind == lexer.TK_IDENT and j + 2 < n
                      and array.at(tokens, j + 1).text == ":"
                      and array.at(tokens, j + 2).kind == lexer.TK_STR {
              let an = ct.text;
              map.put(__ufcs_names, an, 1);
              map.put(__ufcs_modules, an, 1);
              j = j + 3
            } else {
              j = j + 1
            }
          }
        }
      };
      i = i + 1
    }
  };
  ;; 顶层类型别名到 Result/Option 的映射（供 `?` 识别别名返回类型）。
  var ti = 0;
  var td = 0;
  while ti < n {
    let tt = array.at(tokens, ti);
    if tt.kind == lexer.TK_PUNCT and (tt.text == "(" or tt.text == "[" or tt.text == "{") {
      td = td + 1;
      ti = ti + 1
    } else if tt.kind == lexer.TK_PUNCT and (tt.text == ")" or tt.text == "]" or tt.text == "}") {
      if td > 0 { td = td - 1 };
      ti = ti + 1
    } else {
      if td == 0 and tt.kind == lexer.TK_IDENT and tt.text == "let"
         and ti + 1 < n and array.at(tokens, ti + 1).kind == lexer.TK_IDENT {
        let anm = array.at(tokens, ti + 1).text;
        var k = ti + 2;
        while k < n and array.at(tokens, k).text != "="
              and array.at(tokens, k).text != ";" and array.at(tokens, k).text != "{" {
          k = k + 1
        };
        if k + 1 < n and array.at(tokens, k).text == "="
           and array.at(tokens, k + 1).kind == lexer.TK_IDENT {
          let rn = array.at(tokens, k + 1).text;
          if rn == "Result" { map.put(__type_ret_kind, anm, "result") }
          else if rn == "Option" { map.put(__type_ret_kind, anm, "option") }
        }
      };
      ti = ti + 1
    }
  };
  null
};

let __parse_import_sugar = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>, let out<vec<Node>>)<null> {
  let tok = __advance(st);
  let t1 = __peek(st, 0);
  if t1.kind == lexer.TK_STR {
    let mt = __advance(st);
    let alias = __import_alias(mt.sval);
    __declare(st, alias, tok.line, tok.col);
    vec.push(out, __let(tok, alias, __import_node(mt, mt.sval), null));
    __expect_text(st, ";");
    return null
  };
  if t1.kind == lexer.TK_IDENT and __peek(st, 1).text == ":" {
    let atok = __advance(st);
    __advance(st);
    let mt = __peek(st, 0);
    if mt.kind != lexer.TK_STR {
      __error_at(st, "expected module path string after ':' in import", mt)
    };
    __advance(st);
    __declare(st, atok.text, atok.line, atok.col);
    vec.push(out, __let(atok, atok.text, __import_node(mt, mt.sval), null));
    __expect_text(st, ";");
    return null
  };
  if t1.text == "[" {
    __advance(st);
    while __at_text(st, "]") == 0 {
      let cur = __peek(st, 0);
      if cur.kind == lexer.TK_EOF {
        __error(st, "unterminated import [...] list")
      };
      if cur.kind == lexer.TK_STR {
        let mt = __advance(st);
        let alias = __import_alias(mt.sval);
        __declare(st, alias, mt.line, mt.col);
        vec.push(out, __let(mt, alias, __import_node(mt, mt.sval), null))
      } else if cur.kind == lexer.TK_IDENT and __peek(st, 1).text == ":" {
        let atok = __advance(st);
        __advance(st);
        let mt = __peek(st, 0);
        if mt.kind != lexer.TK_STR {
          __error_at(st, "expected module path string after ':' in import", mt)
        };
        __advance(st);
        __declare(st, atok.text, atok.line, atok.col);
        vec.push(out, __let(atok, atok.text, __import_node(mt, mt.sval), null))
      } else {
        __error_at(st, "expected module path string or alias: \"path\" in import [...]", cur)
      };
      if __eat_text(st, ",") is null { break }
    };
    __expect_text(st, "]");
    __expect_text(st, ";");
    return null
  };
  __error_at(st, "expected string, alias: \"path\", or [...] after import", t1);
  null
};

let parse = lmb (let tokens<arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>>,  let file<str>)<record[file:str, statements:arr<Node>]> {
  let st = __state(tokens, file);
  __scan_ufcs(tokens);
  map.clear(__flow_used);
  vec.clear(__extra_stmts);
  map.clear(__trait_names);
  map.clear(__type_names);
  vec.clear(__lambda_rets);
  __push_scope(st);
  let stmts = vec.new();
  while __peek(st, 0).kind != lexer.TK_EOF {
    let pt0 = __peek(st, 0);
    if pt0.kind == lexer.TK_IDENT and pt0.text == "import"
       and __peek(st, 1).text != "(" {
      __parse_import_sugar(st, stmts)
    } else {
      let stmt = __parse_statement(st, 1);
      if stmt is not null { vec.push(stmts, stmt) };
      var ei = 0;
      while ei < vec.len(__extra_stmts) {
        vec.push(stmts, vec.get(__extra_stmts, ei));
        ei = ei + 1
      };
      vec.clear(__extra_stmts)
    }
  };
  var statements = vec.to_array(stmts);
  if map.has(__flow_used, "__nb_flow") == 1 {
    ;; flow<...>[...] 字面量用到了 std/core/flow：在模块开头注入隐藏绑定。
    let t0 = array.at(tokens, 0);
    let pre<vec<Node>> = vec.new();
    vec.push(pre, __let(t0, "__nb_flow", __import_node(t0, "std/core/flow"), null));
    var si = 0;
    while si < array.len(statements) {
      vec.push(pre, array.at(statements, si));
      si = si + 1
    };
    statements = vec.to_array(pre)
  };
  __check_int_literals(file, vec.to_array(st.ints));
  record[ file: file, statements: statements ]
};

;; ═══════════════════════════════════════════════════════════════════════
;; -ast 输出（04 §5.3）
;; ═══════════════════════════════════════════════════════════════════════
;; "与源码同形的紧凑形式，一条语句一行"。stage0 的 _fmt 返回 (文本, 优先级)
;; 但优先级只被原样传回、从未用于加括号——所以这里不需要优先级，直接按
;; 结构拼。规则逐条对 stage0：
;;   * 字面量按 §5.1 归一（十六进制转十进制、浮点 %.17g 补 .0）；
;;   * 多余括号不保留、缩进不保留（本来就没存）；
;;   * 二元/逻辑/比较一律 `l op r`，空格一个；
;;   * 块 `{ stmt stmt }`（空块是 `{  }`——两段空格，与 stage0 的
;;     "{ %s }" % "" 相同）；
;;   * match 的臂用 ", " 连接，臂内是 `pattern [if guard] -> body`。

;; 浮点的调试写法（04 §5.1）：%.17g，若没有 '.' / 'e' / 'E' 就补 ".0"。
;; 注意这条**只管调试输出**：C 产物与 string.to_string_float 都是纯 %.17g。
;; string.to_string 的 float 分支就是纯 %.17g（02 §3.3），所以借它格式化；
;; to_string_float 本身不导出，不在 05 §一 表里，不能直接用。
let __debug_float = lmb (let value<float>)<str> {
  let text = string.to_string(value);
  if string.find(text, ".", 0) < 0 and string.find(text, "e", 0) < 0
     and string.find(text, "E", 0) < 0 {
    return string.format("{}.0", [text])
  };
  text
};

let __fmt_type = lmb (let ty<NodeType>)<str> {
  var text = ty.name;
  if ty.name == "arr" {
    text = string.format("arr<{}>", [__fmt_type(array.at(ty.args, 0))])
  } else if ty.name == "vec" {
    text = string.format("vec<{}>", [__fmt_type(array.at(ty.args, 0))])
  } else if ty.name == "Option" {
    text = string.format("Option<{}>", [__fmt_type(array.at(ty.args, 0))])
  } else if ty.name == "map" {
    text = string.format("map<{}, {}>", [__fmt_type(array.at(ty.args, 0)),
                                         __fmt_type(array.at(ty.args, 1))])
  } else if ty.name == "fn" {
    let parts = vec.new();
    var i = 0;
    while i + 1 < array.len(ty.args) {
      vec.push(parts, __fmt_type(array.at(ty.args, i)));
      i = i + 1
    };
    let ret = array.at(ty.args, array.len(ty.args) - 1);
    text = string.format("fn({})<{}>", [string.join(vec.to_array(parts), ", "),
                                         __fmt_type(ret)])
  } else if ty.name == "__typeset" {
    let parts = vec.new();
    var ti = 0;
    while ti < array.len(ty.args) {
      vec.push(parts, __fmt_type(array.at(ty.args, ti)));
      ti = ti + 1
    };
    text = string.format("<{}>", [string.join(vec.to_array(parts), ", ")])
  } else if array.len(ty.args) > 0 {
    let parts = vec.new();
    var ai = 0;
    while ai < array.len(ty.args) {
      vec.push(parts, __fmt_type(array.at(ty.args, ai)));
      ai = ai + 1
    };
    text = string.format("{}<{}>", [ty.name, string.join(vec.to_array(parts), ", ")])
  } else if ty.name == "record" {
    let parts = vec.new();
    var i = 0;
    while i < array.len(ty.fields) {
      let f = array.at(ty.fields, i);
      vec.push(parts, string.format("{}: {}", [f.name, __fmt_type(f.type)]));
      i = i + 1
    };
    text = string.format("record[{}]", [string.join(vec.to_array(parts), ", ")])
  };
  if ty.nullable == 1 { text = string.format("{}?", [text]) };
  text
};

let __fmt_types = lmb (let types<arr<NodeType>?>)<str> {
  if types is null { return "" };
  let parts = array.filled(array.len(types), "");
  var i = 0;
  while i < array.len(types) {
    array.set_at(parts, i, __fmt_type(array.at(types, i)));
    i = i + 1
  };
  string.format("<{}>", [string.join(parts, ", ")])
};

;; 逗号连接的表达式列表（调用实参、数组元素、record 字段值都靠它）。
let __fmt_list = lmb (let items<arr<Node>>)<str> {
  let parts<arr<str>> = array.filled(array.len(items), "");
  var i = 0;
  while i < array.len(items) {
    array.set_at(parts, i, __fmt(array.at(items, i)));
    i = i + 1
  };
  string.join(parts, ", ")
};

;; 空格连接的语句列表（块体）。
let __fmt_stmts = lmb (let stmts<arr<Node>>)<str> {
  let parts<arr<str>> = array.filled(array.len(stmts), "");
  var i = 0;
  while i < array.len(stmts) {
    array.set_at(parts, i, __fmt_stmt(array.at(stmts, i)));
    i = i + 1
  };
  string.join(parts, " ")
};

;; 一个表达式 -> 文本。按 node.k 分派；k 之外的字段只有对应种类才有。
let __fmt = lmb (let node<Node>)<str> {
  if node.k == ast.K_INT { return string.to_string(node.val) };
  if node.k == ast.K_FLOAT { return __debug_float(node.val) };
  if node.k == ast.K_STR { return lexer.escape_bytes(node.val) };
  if node.k == ast.K_NULL { return "null" };
  if node.k == ast.K_SYM { return node.name };
  if node.k == ast.K_WILD { return "_" };
  if node.k == ast.K_CALL {
    var ta = "";
    if array.len(node.type_args) > 0 { ta = __fmt_types(node.type_args) };
    return string.format("{}{}({})", [__fmt(node.callee), ta,
                                     __fmt_list(node.args)])
  };
  if node.k == ast.K_INDEX {
    return string.format("{}[{}]", [__fmt(node.recv), __fmt(node.index)])
  };
  if node.k == ast.K_FIELD {
    return string.format("{}.{}", [__fmt(node.recv), node.name])
  };
  if node.k == ast.K_CAST {
    return string.format("{}<{}>", [__fmt(node.value), __fmt_type(node.type)])
  };
  if node.k == ast.K_UNARY {
    if node.op == "not" {
      return string.format("not {}", [__fmt(node.x)])
    };
    return string.format("{}{}", [node.op, __fmt(node.x)])
  };
  if node.k == ast.K_BINARY {
    return string.format("{} {} {}", [__fmt(node.l), node.op, __fmt(node.r)])
  };
  if node.k == ast.K_LOGICAL {
    return string.format("{} {} {}", [__fmt(node.l), node.op, __fmt(node.r)])
  };
  if node.k == ast.K_COMPARE {
    return string.format("{} {} {}", [__fmt(node.l), node.op, __fmt(node.r)])
  };
  if node.k == ast.K_BLOCK {
    return string.format("{{ {} }}", [__fmt_stmts(node.body)])
  };
  if node.k == ast.K_IF {
    let text = string.format("if {} {}",
                             [__fmt(node.cond), __fmt(node.then)]);
    if node.els is null { return text };
    return string.format("{} else {}", [text, __fmt(node.els)])
  };
  if node.k == ast.K_WHILE {
    return string.format("while {} {}",
                         [__fmt(node.cond), __fmt(node.body)])
  };
  if node.k == ast.K_FOR {
    return string.format("for {} {}{} in {} {}",
                         [node.mode, node.name, __fmt_types(node.types),
                          __fmt(node.iter), __fmt(node.body)])
  };
  if node.k == ast.K_MATCH {
    return string.format("match {} [ {} ]",
                         [__fmt(node.subject), __fmt_arms(node.arms)])
  };
  if node.k == ast.K_LAMBDA {
    if array.len(node.generics) == 0 {
      return string.format("lmb ({}) {}{}",
                           [__fmt_params(node.params), __fmt(node.body),
                            __fmt_types(node.ret_types)])
    };
    let gparts<vec<str>> = vec.new();
    var gi = 0;
    while gi < array.len(node.generics) {
      let bnd = array.at(node.generic_bounds, gi);
      if array.len(bnd) > 0 {
        vec.push(gparts, string.format("{}: {}", [array.at(node.generics, gi),
                                                  __fmt_types(bnd)]))
      } else {
        vec.push(gparts, array.at(node.generics, gi))
      };
      gi = gi + 1
    };
    return string.format("lmb<{}>({}) {}{}",
                         [string.join(vec.to_array(gparts), ", "),
                          __fmt_params(node.params), __fmt(node.body),
                          __fmt_types(node.ret_types)])
  };
  if node.k == ast.K_RECORD {
    return string.format("record[ {} ]", [__fmt_fields(node.fields)])
  };
  if node.k == ast.K_ARRAY {
    return string.format("[{}]", [__fmt_list(node.elements)])
  };
  if node.k == ast.K_BIND_FUNC {
    return string.format("c_bind_func(\"{}\", [{}], {})",
                         [node.symbol, string.join(node.params, ", "),
                          node.ret])
  };
  if node.k == ast.K_BIND_VALUE {
    return string.format("c_bind_value(\"{}\", {})", [node.symbol, node.ret])
  };
  if node.k == ast.K_BIND_FIELD {
    return string.format("c_bind_field(\"{}\", \"{}\", {})",
                         [node.ctype, node.field, node.role])
  };
  if node.k == ast.K_BIND_FIELD_SET {
    return string.format("c_bind_field_set(\"{}\", \"{}\", {})",
                         [node.ctype, node.field, node.role])
  };
  if node.k == ast.K_BIND_DEREF {
    return string.format("c_bind_deref(\"{}\", {})", [node.ctype, node.role])
  };
  if node.k == ast.K_BIND_DEREF_SET {
    return string.format("c_bind_deref_set(\"{}\", {})",
                         [node.ctype, node.role])
  };
  if node.k == ast.K_BIND_ALLOC {
    return string.format("c_bind_alloc(\"{}\")", [node.ctype])
  };
  if node.k == ast.K_IMPORT {
    return string.format("import(\"{}\")", [node.module])
  };
  diag.panic(string.format("cannot format AST node '{}'", [ast.kind_name(node.k)]));
  ""
};

let __fmt_arms = lmb (let arms<arr<record[k:int, pattern:Node, guard:Node?, body:Node]>>)<str> {
  let parts<arr<str>> = array.filled(array.len(arms), "");
  var i = 0;
  while i < array.len(arms) {
    let arm = array.at(arms, i);
    var text<str> = __fmt(arm.pattern);
    if arm.guard is not null {
      text = string.format("{} if {}", [text, __fmt(arm.guard)])
    };
    array.set_at(parts, i,
                 string.format("{}: {}", [text, __fmt(arm.body)]));
    i = i + 1
  };
  string.join(parts, ", ")
};

let __fmt_params = lmb (let params<arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>>)<str> {
  let parts<arr<str>> = array.filled(array.len(params), "");
  var i = 0;
  while i < array.len(params) {
    let p = array.at(params, i);
    array.set_at(parts, i, string.format("{} {}{}",
                                          [p.mode, p.name, __fmt_types(p.types)]));
    i = i + 1
  };
  string.join(parts, ", ")
};

let __fmt_fields = lmb (let fields<arr<record[name:str, value:Node, line:int, col:int]>>)<str> {
  let parts<arr<str>> = array.filled(array.len(fields), "");
  var i = 0;
  while i < array.len(fields) {
    let f = array.at(fields, i);
    array.set_at(parts, i, string.format("{}: {}", [f.name, __fmt(f.value)]));
    i = i + 1
  };
  string.join(parts, ", ")
};

;; 一条语句 -> 文本（末尾带分号的规则与源码一致）。
let __fmt_stmt = lmb (let stmt<Node>)<str> {
  if stmt.k == ast.K_LET {
    return string.format("let {}{} = {};", [stmt.name, __fmt_types(stmt.types),
                                            __fmt(stmt.value)])
  };
  if stmt.k == ast.K_VAR {
    return string.format("var {}{} = {};", [stmt.name, __fmt_types(stmt.types),
                                            __fmt(stmt.value)])
  };
  if stmt.k == ast.K_ASSIGN {
    return string.format("{} = {};", [__fmt(stmt.target), __fmt(stmt.value)])
  };
  if stmt.k == ast.K_RETURN {
    if stmt.value is null { return "return;" };
    return string.format("return {};", [__fmt(stmt.value)])
  };
  if stmt.k == ast.K_BREAK { return "break;" };
  if stmt.k == ast.K_CONTINUE { return "continue;" };
  if stmt.k == ast.K_EXPR_STMT {
    if stmt.semi == 1 { return string.format("{};", [__fmt(stmt.expr)]) };
    return __fmt(stmt.expr)
  };
  if stmt.k == ast.K_ENUM_DECL {
    let parts<vec<str>> = vec.new();
    let vars = stmt.variants;
    var vi = 0;
    while vi < array.len(vars) {
      let vr = array.at(vars, vi);
      let fparts<vec<str>> = vec.new();
      var fi = 0;
      while fi < array.len(vr.fields) {
        let ff = array.at(vr.fields, fi);
        vec.push(fparts, string.format("{}: {}", [ff.name, __fmt_type(ff.type)]));
        fi = fi + 1
      };
      vec.push(parts, string.format("{} = {} [ {} ]",
        [vr.name, vr.tag, string.join(vec.to_array(fparts), ", ")]));
      vi = vi + 1
    };
    var eps = "";
    if array.len(stmt.params) > 0 {
      eps = string.format("<{}>", [string.join(stmt.params, ", ")])
    };
    return string.format("enum {}{} [ {} ]", [stmt.name, eps,
      string.join(vec.to_array(parts), ", ")])
  };
  if stmt.k == ast.K_TYPE_ALIAS {
    var ps = "";
    if array.len(stmt.params) > 0 {
      ps = string.format("<{}>", [string.join(stmt.params, ", ")])
    };
    return string.format("let {}{} = {};", [stmt.name, ps,
                                            __fmt_type(stmt.type)])
  };
  if stmt.k == ast.K_TRAIT_DECL {
    return string.format("let {} = trait[...];", [stmt.name])
  };
  if stmt.k == ast.K_IMPL_DECL {
    return string.format("let {}<{}> = impl[...];", [stmt.trait_name, __fmt_type(stmt.target)])
  };
  diag.panic(string.format("cannot format statement '{}'", [ast.kind_name(stmt.k)]));
  ""
};

;; -ast 的正式输出：每个顶层语句一行，末尾补一个换行；没有语句就不输出
;; 任何字节（stage0：`"\n".join(...) + ("\n" if stmts else "")`）。
let format_ast = lmb (let module_ast<record[file:str, statements:arr<Node>]>)<str> {
  let stmts = module_ast.statements;
  if array.len(stmts) == 0 { return "" };
  let lines = array.filled(array.len(stmts), "");
  var i = 0;
  while i < array.len(stmts) {
    array.set_at(lines, i, __fmt_stmt(array.at(stmts, i)));
    i = i + 1
  };
  string.format("{}\n", [string.join(lines, "\n")])
};

export parse, format_ast;

let __parse_if_els = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node?> {
  if __at_keyword(st, "else") == 0 { return null };
  __advance(st);
  if __at_text(st, "{") == 1 { return __parse_block(st) };
  __parse_expr(st)
};

let __parse_match_guard = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node?> {
  if __at_keyword(st, "if") == 0 { return null };
  __advance(st);
  __parse_expr(st)
};

let __parse_return_value = lmb (let st<record[tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, file:str, pos:int, scopes:vec<map<str,int>>, loop_depth:int, lambda_depth:int, import_ok:int, depth:int, ints:vec<record[k:int, line:int, col:int, val:int, big:int]>, lmb_seen:int]>)<Node?> {
  let nxt = __peek(st, 0);
  if nxt.text == ";" or nxt.text == "}" or nxt.kind == lexer.TK_EOF {
    return null
  };
  __parse_expr(st)
};
