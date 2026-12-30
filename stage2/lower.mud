;; stage1/lower.mud — 编译期名字解析 + AST → 降级语句（spec/04-interfaces.md §3、
;; spec/09-lowering.md）
;;
;; 本文件是 stage0/lower.py（1305 行）的逐函数移植，目标不是"行为一致"，而是
;; 产出的数据与 stage0 的 dict **逐键、逐字符串**一致——emit_c.mud 与 -ir 打印
;; 直接按这些键取值，任何一处文本差一个字符，fixpoint 就不成立（06 §2）。
;;
;; ── 产出的形状（与 stage0 lower.py 的 dict 一一对应）─────────────────────
;;     module = record[ name, mangled, file_id, init, fns, glue ]
;;     fn     = record[ name, lines, ir, temps, argv, id, file_id, line, col,
;;                      params ]
;;     init   = record[ name, lines, ir, temps, argv ]   ;; 没有 id/line/…
;;     argv   的元素 = record[ name, size ]              ;; stage0 的 (name,size)
;;     lines / ir / glue = 字符串数组（一行一条，不带缩进；emit 负责缩进）
;;     temps   = 本函数用掉的临时变量个数（emit 要声明 t0..t{temps-1}）
;;
;; stage0 的 Lowerer / FnCtx / Entry / Frame / Atom / Temp / _Capture 六个类
;; 在 nblang 里没有对应物，全部拆成"record + 第一个参数传 record"的自由函数：
;;   * Lowerer -> __lowerer() 造的状态 record（这里是 lower_module 的局部量 st）；
;;   * FnCtx    -> __ctx_new() 造的 record（lines/ir/temps/labels/… 都在里面）；
;;   * Entry    -> record[ name, frozen, idx, getter ]，idx = -1 表示动态读取；
;;   * Frame    -> record[ entries, table, count ]；
;;   * Atom/Temp-> record[ kind, c, ir ]（kind = "atom" | "temp"）。stage0 用
;;                 isinstance 判别，这里用 kind 字段；c_of/ir_of 就是取字段。
;;   * _Capture -> record[ lines, ir, old_lines, old_ir ]，靠交换 ctx.lines /
;;                 ctx.ir 实现"输出临时重定向"，见 __capture / __capture_end。
;;
;; ── 移植时最容易踩的五个坑（都在下面注释里再标一次）────────────────────
;; 1. 计数器顺序：temp/argv/save/label 都是"函数内全局递增不回收"，而且 stage0
;;    在**哪个位置**取号决定了编号，所以模板里取号的先后顺序必须逐行照抄。
;;    09 §5 各模板里的 t0/t1 只是示意，真正的号由这里定。
;; 2. capture/replay：Python 用 with 把右侧表达式的输出暂存，等控制流的主干
;;    写完再插回去。nblang 没有异常，但这里的"进出"是显式两次调用；嵌套
;;    capture 靠 old_lines/old_ir 保存外层缓冲，天然可重入。
;; 3. 删除未使用标签：09 §10 第 8 条要求产物 -Wall 无 warning，未被 goto 用
;;    到的标签要删掉。nblang 没有 re，这里手写"找 goto 目标 + 整行匹配"。
;; 4. c_bind_* 的 <idx> 按**源码位置**排（07 §8），不是按降级顺序；所以先
;;    泛型遍历模块 AST 收集绑定节点，再按 (line,col) 插入排序编号。
;; 5. 名字解析在编译期：Sym → (depth, idx)，找不到是编译错误 `unbound: x`
;;    （diag.error_at 退 1），不是 panic。c_bind_value 的绑定不占槽位，
;;    读取点调零参 getter（entry.idx = -1），所以它也不能被赋值。
;;
;; ── 和 stage0 的三处"语言层差异"────────────────────────────────────────
;; a. stage0 用 messages.error 记账后抛 LowerError，由 nblc 汇总；stage1 的
;;    diag.error_at 直接打印汇总行并退 1（两侧 stderr 因此仍逐字节相同）。
;; b. AST 节点不带 file 字段（parser.mud 文件头：一个模块共享显示名），所以
;;    报错位置里的文件名统一取 info.name（04 §1：模块名，不是路径）。
;; c. panic 消息里 stage0 的 %r 无法复现（节点没有 repr），此时只保留消息
;;    主干；这些分支都是编译器自身不变量，正常语料不会走到。
;;
;; 依赖：stage1/diag、stage1/lexer（-ir 的 str 立即数转义）、
;;       std/core/{array,string,vec,map}。不 import parser：只按 04 §2 的字段
;;       形状读 AST，不回调解析器函数。

let diag   = import("diag");
let ast = import("ast");
let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");
let map    = import("std/core/map");
let lexer  = import("lexer");

;; 命名类型集（type Numeric = <int,float>;）→ 可特化的具体标量域。
let __concept_dom<map<str,arr<str>>> = map.new();
let __raw_sigs<map<str,arr<int>>> = map.new();
let __raw_ret<map<str,int>> = map.new();
let __impl_fns<map<str,str>> = map.new();
let __gen_impl_defs<map<str,record[trait_name:str, t_params:arr<str>, target:NodeType, mv:Node]>> = map.new();
var __cur_ret_unbox<int> = 0;

let __split_top_commas = lmb (let s<str>)<arr<str>> {
  let out<vec<str>> = vec.new();
  let n = array.len(string.bytes(s));
  var depth = 0;
  var start = 0;
  var i = 0;
  while i < n {
    let b = string.byte_at(s, i);
    if b == 60 { depth = depth + 1 }
    else if b == 62 { if depth > 0 { depth = depth - 1 } }
    else if b == 44 and depth == 0 {
      var a = start;
      while a < i and string.byte_at(s, a) == 32 { a = a + 1 };
      var e = i;
      while e > a and string.byte_at(s, e - 1) == 32 { e = e - 1 };
      vec.push(out, string.slice(s, a, e));
      start = i + 1
    };
    i = i + 1
  };
  var a2 = start;
  while a2 < n and string.byte_at(s, a2) == 32 { a2 = a2 + 1 };
  var e2 = n;
  while e2 > a2 and string.byte_at(s, e2 - 1) == 32 { e2 = e2 - 1 };
  if e2 > a2 { vec.push(out, string.slice(s, a2, e2)) };
  vec.to_array(out)
};

let __gen_impl_bind = lmb (let pat<NodeType>, let concrete<str>, let t_params<arr<str>>, let out<map<str,str>>)<null> {
  if array.len(pat.args) == 0 {
    var pi = 0;
    while pi < array.len(t_params) {
      if array.at(t_params, pi) == pat.name {
        map.put(out, pat.name, concrete);
        return null
      };
      pi = pi + 1
    };
    return null
  };
  let n = array.len(string.bytes(concrete));
  var lt = -1;
  var gt = -1;
  var i = 0;
  while i < n {
    let b = string.byte_at(concrete, i);
    if b == 60 and lt < 0 { lt = i }
    else if b == 62 { gt = i };
    i = i + 1
  };
  if lt >= 0 and gt > lt {
    let inner = string.slice(concrete, lt + 1, gt);
    let parts = __split_top_commas(inner);
    var ai = 0;
    while ai < array.len(pat.args) and ai < array.len(parts) {
      __gen_impl_bind(array.at(pat.args, ai), array.at(parts, ai), t_params, out);
      ai = ai + 1
    }
  };
  null
};

;; 当前正在生成的泛型单态实例：类型参数名 -> 具体类型名（如 T -> float）。
var __lt_params<map<str,str>> = map.new();

;; 把类型模板里的泛型参数名替换为当前实例的具体类型名（不使用 std 的
;; string.replace，避免编译器自举时依赖其较新的实现细节）。
let __lt_subst = lmb (let s<str>)<str> {
  if map.len(__lt_params) == 0 { return s };
  var res = s;
  let keys = map.keys(__lt_params);
  var ki = 0;
  while ki < array.len(keys) {
    let k = array.at(keys, ki);
    let kv = map.get(__lt_params, k);
    if kv != null {
      let kvs = kv;
      if kvs != k {
        let klen = array.len(string.bytes(k));
        if klen > 0 {
          var go = 1;
          while go == 1 {
            let idx = string.find(res, k, 0);
            if idx < 0 or string.find(kvs, k, 0) >= 0 {
              go = 0
            } else {
              let left = string.slice(res, 0, idx);
              let rlen = array.len(string.bytes(res));
              let right = string.slice(res, idx + klen, rlen);
              res = string.join([left, kvs, right], "")
            }
          }
        }
      }
    };
    ki = ki + 1
  };
  res
};

;; 私有再绑定（02 §3.0）：c_float 要的是"纯 %.17g"，string.mud 内部虽然绑了
;; 同一个 runtime 符号，但按 02 的"唯一导出"它没有 export。这里做一次不导出
;; 的再绑定，符号仍是 nb_to_string_float，行为就是 snprintf("%.17g")。
;; 这不是重复实现：全仓库只有 runtime 一个 %.17g 真相。
let to_string_float = c_bind_func("nb_to_string_float", [value], value);

;; 64 位整数下界（与 lexer/parser/01 §7.1 同一个值）。写 `-9223372036854775807
;; - 1` 而不是十进制直写：INT64_MIN 没有正的十进制字面量表示。
let INT_MIN = -9223372036854775807 - 1;

;; 四种绑定形式以外还有两种"读写操作"，07 §8 的 _BIND_TYPES 一共六种；
;; c_bind_value 不占 <idx>（单独用 nb_v_* 命名），所以不在这张表里。
let __is_bind_kind = lmb (let k<int>)<int> {
  if k == ast.K_BIND_FUNC { return 1 };
  if k == ast.K_BIND_FIELD { return 1 };
  if k == ast.K_BIND_FIELD_SET { return 1 };
  if k == ast.K_BIND_DEREF { return 1 };
  if k == ast.K_BIND_DEREF_SET { return 1 };
  if k == ast.K_BIND_ALLOC { return 1 };
  0
};

;; ═══════════════════════════════════════════════════════════════════════
;; C / IR 文本工具（stage0 lower.py 的 cstr / c_int / c_float / ir_float /
;; mangle / _sanitize 六个模块级函数）
;; ═══════════════════════════════════════════════════════════════════════

;; 三位八进制转义（0..255）。cstr 用 \%03o 而不是 \xNN：\x 会贪婪吞掉后面
;; 的十六进制字符（"\x41" "B" 拼起来歧义），三位定长八进制不会（09 §5.1）。
let __oct3 = lmb (let b<int>)<str> {
  let hi<int> = b >> 6;
  let mid<int> = (b >> 3) & 7;
  let lo<int> = b & 7;
  string.format("\\{}{}{}",
                [string.character(48 + hi), string.character(48 + mid),
                 string.character(48 + lo)])
};

;; 字节串 → C 字符串字面量（stage0 lower.cstr）。转义顺序与 stage0 完全一致：
;; `"` `\` `\n` `\t` 之外，可打印 ASCII 原样，其余三位八进制。
;; 注意：这是**C 侧**的写法；-ir 里的 str 立即数用 lexer.escape_bytes（\xNN），
;; 两者不同（04 §5.1 明文规定），别顺手合并。
let __cstr = lmb (let data<str>)<str> {
  let parts<vec<str>> = vec.new();
  vec.push(parts, "\"");
  var i = 0;
  while i < array.len(data) {
    let b = array.at(data, i);
    if b == 34 {
      vec.push(parts, "\\\"")
    } else if b == 92 {
      vec.push(parts, "\\\\")
    } else if b == 10 {
      vec.push(parts, "\\n")
    } else if b == 9 {
      vec.push(parts, "\\t")
    } else if b >= 32 and b <= 126 {
      vec.push(parts, string.character(b))
    } else {
      vec.push(parts, __oct3(b))
    };
    i = i + 1
  };
  vec.push(parts, "\"");
  string.join(vec.to_array(parts), "")
};

;; 整数 → C 的 int64 字面量（stage0 lower.c_int）。INT64_MIN 不能写成负字面量
;; （C 里 -9223372036854775808 是"一元减 2^63"，2^63 已经越界），只能用
;; `(-9223372036854775807LL - 1LL)` 这个惯用写法。
let __c_int = lmb (let value<int>)<str> {
  if value == INT_MIN {
    return "(-9223372036854775807LL - 1LL)"
  };
  string.format("{}LL", [value])
};

;; float → C 字面量：**纯 %.17g**，不补 ".0"（09 §10 第 7 条；C 的 `1.` 与
;; `1.0` 都是 double，补 .0 只会让文本与 stage0 不同）。
;; runtime 的 nb_to_string_float 就是 snprintf("%.17g")，直接复用。
let __c_float = lmb (let value<float>)<str> {
  to_string_float(value)
};

;; -ir 的浮点立即数：%.17g 后**补 ".0"**（04 §5.1）。stage0 是 util.debug_float，
;; 这里照抄它的判据：没有 '.' / 'e' / 'E' 才补。
let __ir_float = lmb (let value<float>)<str> {
  let text = to_string_float(value);
  if string.find(text, ".", 0) < 0
     and string.find(text, "e", 0) < 0
     and string.find(text, "E", 0) < 0 {
    string.format("{}.0", [text])
  } else {
    text
  }
};

;; 模块名 → C 标识符（09 §3 的单射规则，stage0 lower.mangle）。
;; **顺序不能换**：先 `_`→`_U_`，再 `/`→`_S_`；否则 `_S_` 里的 `_` 会被
;; 第一步再编码一遍。单射是必须的：`a/b` 与 `a__b` 不能撞成同一个全局。
;; nblang 没有 str.replace，这里逐字节重写一遍（模块名按 08 §1 是 ASCII，
;; 用 string.character 逐字节还原不会破坏 UTF-8 之外的东西）。
let mangle = lmb (let module_name<str>)<str> {
  let parts<vec<str>> = vec.new();
  var i<int> = 0;
  while i < array.len(module_name) {
    let c = array.at(module_name, i);
    if c == 95 {
      vec.push(parts, "_U_")
    } else if c == 47 {
      vec.push(parts, "_S_")
    } else {
      vec.push(parts, string.character(c))
    };
    i = i + 1
  };
  string.join(vec.to_array(parts), "")
};

;; 非 [A-Za-z0-9_] 一律换成 `_`（stage0 lower._sanitize）。c_bind_value 的
;; getter 名 nb_v_<sanitized> 用它；模块名与绑定名都是 ASCII 标识符，所以
;; 这里只做 ASCII 判定（stage0 的 str.isalnum 是 Unicode 的，但输入里不会
;; 出现非 ASCII）。
let __sanitize = lmb (let name<str>)<str> {
  let parts<vec<str>> = vec.new();
  var i<int> = 0;
  while i < array.len(name) {
    let c = array.at(name, i);
    let keep = (c >= 48 and c <= 57) or (c >= 65 and c <= 90)
               or (c >= 97 and c <= 122) or c == 95;
    if keep {
      vec.push(parts, string.character(c))
    } else {
      vec.push(parts, "_")
    };
    i = i + 1
  };
  string.join(vec.to_array(parts), "")
};

;; 静态化用的空记录占位：只作为可空局部状态的非空初始值，不被修改。
let __empty_specs<map<str,str>> = map.new();
let __zero_atom = record[ kind: "atom", c: "", ir: "", ty: 0 ];
let __zero_scope = record[ c: "", ir: "" ];
let __zero_cap = record[ lines: vec.new(), ir: vec.new(),
                         old_lines: vec.new(), old_ir: vec.new() ];

;; ═══════════════════════════════════════════════════════════════════════
;; 表达式值：原子（内联进 C）或临时变量（stage0 的 Atom / Temp）
;; ═══════════════════════════════════════════════════════════════════════
;; stage0 用 isinstance(value, Atom) 判别；nblang 的 record 不能比类型，
;; 所以多带一个 kind 字段。Temp 的 c 与 ir 都是变量名，Atom 的 c 是 C 表达式、
;; ir 是 IR 表达式（例如 c = "nb_slot_get(cur, 0, 1)"，ir = "slot_get 0 1"）。

let __atom = lmb (let c<str>, let ir<str>)<record[kind:str, c:str, ir:str, ty:int]> {
  record[ kind: "atom", c: c, ir: ir, ty: 0 ]
};

let __atom_t = lmb (let c<str>, let ir<str>, let ty<int>)<record[kind:str, c:str, ir:str, ty:int]> {
  record[ kind: "atom", c: c, ir: ir, ty: ty ]
};

let __temp_value = lmb (let name<str>)<record[kind:str, c:str, ir:str, ty:int]> {
  record[ kind: "temp", c: name, ir: name, ty: 0 ]
};

;; 去装箱（v3.59）：ty=0 是 NbVal（boxed），1 是 C int64_t，2 是 C double。
let __box_c = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<str> {
  if value.ty == 1 { return string.format("nb_int({})", [value.c]) };
  if value.ty == 2 { return string.format("nb_float({})", [value.c]) };
  value.c
};

let __box_value = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<record[kind:str, c:str, ir:str, ty:int]> {
  if value.ty == 0 { return value };
  __atom(__box_c(value), value.ir)
};

let __coerce_i = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<str> {
  if value.ty == 1 { return value.c };
  string.format("nbx_unbox_i({})", [value.c])
};

let __coerce_f = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<str> {
  if value.ty == 2 { return value.c };
  string.format("nbx_unbox_f({})", [value.c])
};

let __c_of  = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<str> { value.c };
let __ir_of = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<str> { value.ir };
let __is_temp = lmb (let value<record[kind:str, c:str, ir:str, ty:int]>)<int> { value.kind == "temp" };

let __needs_eval = lmb (let c<str>)<int> {
  if string.starts_with(c, "nb_str_ref(") == 1 { return 0 };
  if c == "nb_null()" { return 0 };
  if string.contains(c, "nbx_") == 1 { return 1 };
  if string.count(c, "nb_") > 1 { return 1 };
  if string.starts_with(c, "nb_int(") == 1 { return 0 };
  if string.starts_with(c, "nb_float(") == 1 { return 0 };
  if string.contains(c, "nb_") == 1 { return 1 };
  0
};

;; ═══════════════════════════════════════════════════════════════════════
;; 名字表：Entry（槽位登记项）与 Frame（一个词法块）
;; ═══════════════════════════════════════════════════════════════════════
;; Entry.idx = -1 是哨兵，等价于 stage0 的 idx=None：c_bind_value 不占槽位，
;; 读取时调 getter、赋值时是编译错误（07 §8）。
;; imp = 该绑定直接绑到哪个 import(...)（否则 null）。模块字段定址要用它，
;; 见 __lower_expr 的 Field 分支。
;; direct = 该绑定直接绑到哪个 c_bind_func 的 glue（否则 null）。调用点可以
;; 直接调 glue，省掉"读记录字段 → 取闭包 → 间接跳转"。只对 `let` 成立：
;; `var` 可能被改写，闭包也可能被传出去，所以那种情况仍走 nb_call。
;; shape = `let r = record[...]` / `let a = r` 的已知字段名数组（否则 null）；
;; 字段顺序在构造时固定，字段读取可以编译期定址（v3.49）。
;; local = 非捕获函数的顶层绑定用的 C 局部变量名（否则 null，走槽位）。
;; checked = 1 时读局部变量不需要 uninit 检查（参数固定已初始化）。
;; fn_id = 该绑定是模块顶层 `let f = lmb ...` 时的函数编号（否则 -1）；
;; 调用点可直调 fn_<id>(NULL, argv, argc)（v3.55）。
let __entry = lmb (let name<str>, let frozen<int>, let idx<int>, let getter<str?>, let imp<str>,
                   let direct<str?>, let shape<arr<str>>, let local<str?>, let checked<int>)<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]> {
  record[ name: name, frozen: frozen, idx: idx, getter: getter, imp: imp,
          direct: direct, shape: shape, local: local, checked: checked,
          fn_id: -1, fn_ref: null, fn_specs: __empty_specs, line: 0, col: 0, unbox: 0,
          init_name: null, cb_sym: null, stack_rec: 0,
          stack_shape: null, stack_n: 0 ]
};

;; Frame.table 是 map（名字 → Entry），entries 是插入序（emit_defs 按它建槽），
;; count 是本块已分配的槽位数。注意 table 里同名覆盖与 stage0 的 dict 一致：
;; parser 已经在同一作用域拒绝重复绑定，正常语料走不到覆盖分支。
let __frame_new = lmb ()<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]> {
  record[ entries: vec.new(), table: map.new(), count: 0,
          local_prefix: null ]
};

;; 登记一个绑定并返回 Entry（stage0 Frame.declare）。
;; getter 非 null 时：c_bind_value 的动态读取项，frozen 恒 1、不占槽。
let __frame_declare = lmb (let frame<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, let name<str>, let frozen<int>, let getter<str?>, let imp<str>,
                            let direct<str?>)<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]> {
  ;; getter 是 str 或 null（不是引用值），所以用 == / != 判空；用 is 会 panic
  ;; `is needs reference values`。
  if getter != null {
    let entry = __entry(name, 1, -1, getter, imp, null, [], null, 0);
    map.put(frame.table, name, entry);
    vec.push(frame.entries, entry);
    entry
  } else {
    var local<str?> = null;
    if frame.local_prefix != null {
      local = string.format("{}_{}", [frame.local_prefix, frame.count])
    };
    let entry = __entry(name, frozen, frame.count, null, imp, null, [],
                        local, 0);
    frame.count = frame.count + 1;
    map.put(frame.table, name, entry);
    vec.push(frame.entries, entry);
    entry
  }
};

;; ═══════════════════════════════════════════════════════════════════════
;; 一个 C 函数的降级状态（stage0 FnCtx）；第一个参数永远是它
;; ═══════════════════════════════════════════════════════════════════════
;; 字段对应 stage0：
;;   lines/ir  —— 输出缓冲（capture 时会被整体换掉，见 __capture）
;;   temps     —— 下一个临时变量号（函数内全局递增，不回收）
;;   argv      —— 实参数组声明：record[ name: "a0", size: 2 ]
;;   labels    —— 下一个标签号（同样不回收）
;;   saves     —— 下一个 save 变量号
;;   scopes    —— 词法块栈（vec of Frame），末尾是当前块
;;   loops     —— 循环栈：record[ brk, cont, save_depth ]（stage0 的三元组）
;;   saves_active —— 当前词法块对应的 save 变量，由内到外
let __ctx_new = lmb (let name<str>)<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]> {
  record[ name: name, lines: vec.new(), ir: vec.new(), temps: 0,
          argv: vec.new(), labels: 0, saves: 0,
          scopes: vec.new(), loops: vec.new(), saves_active: vec.new(),
          statics: vec.new(), decls: vec.new(),
          tables: 0, stacked: 0, lits: 0, caches: 0, shapes: 0,
          localize: 0, local_blocks: 0 ]
};

;; 一条 C 语句配一条 IR 行（stage0 FnCtx.emit）。stage0 允许 ir=None 只写 C，
;; 但 lower.py 里所有调用点都成对给，这里保持"必须成对"，少一个参数就编译不过，
;; 反而能挡住漏写 IR 行的移植错误。
let __emit = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let c_line<str>, let ir_line<str>)<null> {
  vec.push(ctx.lines, c_line);
  vec.push(ctx.ir, ir_line);
  null
};

;; 09 §6：每条语句前一行 nb_set_here(file_id, line, col)（stage0 emit_here）。
;; 位置放在 lowerer（st）而不是 ctx 上：嵌套 lmb 降级时左右两侧共用同一个
;; "当前语句位置"，stage0 的 self.here 也正是放在 Lowerer 上的。
;;
;; 09 §6.1（v3.33）：--release 下**完全不生成**这一行（C 与 -ir 都不生成），
;; nb_here 保持初值 line=0，panic 自动落到 01 §9.1 的 `panic: <msg>` 形式。
;; 所以这里不是"生成后再删"，而是生成阶段就跳过——两种模式的产物本就不该
;; 逐字节相同（04 §8 明文：不同模式的产物不可比）。
let __emit_here = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>, let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<null> {
  if st.release == 1 { return null };
  __emit(ctx,
         string.format("nb_set_here({}, {}, {});",
                       [st.module_file_id, st.here_line, st.here_col]),
         string.format("here {} {} {}",
                       [st.module_file_id, st.here_line, st.here_col]))
};

;; ── 计数器（09 §4：函数内全局递增、不回收）────────────────────────────
let __new_temp = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<str> {
  let name = string.format("t{}", [ctx.temps]);
  ctx.temps = ctx.temps + 1;
  name
};

;; 实参数组：a<下一个数>[size]。stage0 用的是 len(self.argv)，与计数器等价
;; （argv 只增不减）。
let __new_argv_slot = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let size<int>)<str> {
  let name = string.format("a{}", [vec.len(ctx.argv)]);
  vec.push(ctx.argv, record[ name: name, size: size ]);
  name
};

let __new_save = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<str> {
  let name = string.format("save{}", [ctx.saves]);
  ctx.saves = ctx.saves + 1;
  name
};

let __new_label = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<str> {
  let name = string.format("L{}", [ctx.labels]);
  ctx.labels = ctx.labels + 1;
  name
};

;; ── capture / replay（stage0 _Capture 上下文管理器）────────────────────
;; 用途：lower_if / lower_while / lower_for / lower_logical / lower_match 要
;; "先降级子表达式、但把它的语句暂存"，等控制流骨架（标签、goto）写完再把
;; 暂存段插回 ctx。Python 用 with 把 ctx.lines/ctx.ir 换成私有 list；这里
;; 同样交换，只是分成 __capture（进入）与 __capture_end（退出）两步。
;;
;; 可嵌套：old_lines/old_ir 记住"进入时"的缓冲（也就是外层 capture 的缓冲），
;; 退出时换回去，所以多层 capture 不会串。
let __capture = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<record[lines:vec<str>, ir:vec<str>, old_lines:vec<str>, old_ir:vec<str>]> {
  let cap = record[ lines: vec.new(), ir: vec.new(),
                    old_lines: ctx.lines, old_ir: ctx.ir ];
  ctx.lines = cap.lines;
  ctx.ir = cap.ir;
  cap
};

let __capture_end = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let cap<record[lines:vec<str>, ir:vec<str>, old_lines:vec<str>, old_ir:vec<str>]>)<null> {
  ctx.lines = cap.old_lines;
  ctx.ir = cap.old_ir;
  null
};

;; 把暂存段追加回当前缓冲（stage0 replay）。顺序：先 lines 再 ir——两侧是
;; 各自独立的数组，顺序不影响内容，但照抄 stage0。
let __replay = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let cap<record[lines:vec<str>, ir:vec<str>, old_lines:vec<str>, old_ir:vec<str>]>)<null> {
  let n_lines = vec.len(cap.lines);
  var i = 0;
  while i < n_lines {
    vec.push(ctx.lines, vec.get(cap.lines, i));
    i = i + 1
  };
  let n_ir = vec.len(cap.ir);
  i = 0;
  while i < n_ir {
    vec.push(ctx.ir, vec.get(cap.ir, i));
    i = i + 1
  };
  null
};

;; ── 未使用标签清理（stage0 FnCtx.finish）──────────────────────────────
;; 09 §10 第 8 条：产物要能过 -Wall，-Wunused-label 会把"for 的 continue
;; 标签但循环体里没有 continue"这种正常情况报出来。stage0 的做法：
;;   1. 用正则 `goto (L\d+);` 从**全部 C 行**里收集用到的标签；
;;   2. 丢掉整行形如 `L3:;`（C） / `L3:`（IR）且标签不在集合里的行。
;; nblang 没有 re，这里手写两个小解析器（整行匹配 + 找 goto 目标）。

;; vec 里有没有 value（字符串线性查；标签数量是每函数几十个，够用）。
let __vec_has = lmb (let items<vec<str>>, let value<str>)<int> {
  let arr<arr<str>> = vec.to_array(items);
  var i<int> = 0;
  var found<int> = 0;
  while i < array.len(arr) and found == 0 {
    if array.at(arr, i) == value { found = 1 };
    i = i + 1
  };
  found
};

;; 从一行 C 里找 `goto L<n>;` 的标签名；没有返回 null。
;; 可能的两种 C 行：`goto L3;` 与 `if (!nb_truth(t0)) goto L3;`（还有 for 的
;; `if (t3.u.i >= t2.u.i) goto L1;`），共同点是都含 "goto " 且标签紧跟其后、
;; 以 ';' 结束。每行最多一个 goto，所以找到第一个就够。
let __goto_label = lmb (let line<str>)<str?> {
  let pos = string.find(line, "goto ", 0);
  if pos < 0 { return null };
  var i = pos + 5;
  let n<int> = array.len(line);
  if i >= n { return null };
  if array.at(line, i) != 76 { return null };     ;; 'L'
  i = i + 1;
  var digits = 0;
  while i < n and array.at(line, i) >= 48 and array.at(line, i) <= 57 {
    i = i + 1;
    digits = digits + 1
  };
  if digits == 0 { return null };
  if i >= n { return null };
  if array.at(line, i) != 59 { return null };     ;; ';'
  string.slice(line, pos + 5, i)
};

;; 整行是不是标签行："L<digits><suffix>"。suffix 是 ":;"（C）或 ":"（IR）。
;; 返回 "L<digits>"，不是标签行返回 null。
;;
;; 注意必须**整行**匹配：`if (x) goto L3;` 这类行虽然含 L3 但不是标签定义行，
;; 早退条件（首字符必须是 'L'、数字后必须立刻接 suffix、且到行尾）把它排除。
let __label_line = lmb (let line<str>, let suffix<str>)<str?> {
  let n<int> = array.len(line);
  let m<int> = array.len(suffix);
  if n < 2 + m { return null };
  if array.at(line, 0) != 76 { return null };     ;; 'L'
  var i = 1;
  while i < n and array.at(line, i) >= 48 and array.at(line, i) <= 57 {
    i = i + 1
  };
  if i == 1 { return null };                      ;; 至少要一位数字
  if i != n - m { return null };                  ;; 数字必须正好接 suffix
  if array.slice(line, i, n) != suffix { return null };
  string.slice(line, 0, i)
};

;; 收尾：删未使用标签，返回 stage0 finish() 的 dict 形状（fn 的公共五字段）。
;; 注意 lines/ir 先转 array 再过滤；返回值是 record 而不是 dict，能直接喂给
;; __fn_record 补 id/line/col/params。
let __finish = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]> {
  let lines<arr<str>> = vec.to_array(ctx.lines);
  let used<vec<str>> = vec.new();
  var i<int> = 0;
  while i < array.len(lines) {
    let lab = __goto_label(array.at(lines, i));
    if lab != null {
      if __vec_has(used, lab) == 0 { vec.push(used, lab) }
    };
    i = i + 1
  };

  let kept_lines<vec<str>> = vec.new();
  i = 0;
  while i < array.len(lines) {
    let line = array.at(lines, i);
    let lab = __label_line(line, ":;");
    if lab == null {
      vec.push(kept_lines, line)
    } else if __vec_has(used, lab) == 1 {
      vec.push(kept_lines, line)
    };
    i = i + 1
  };

  let ir<arr<str>> = vec.to_array(ctx.ir);
  let kept_ir<vec<str>> = vec.new();
  i = 0;
  while i < array.len(ir) {
    let line = array.at(ir, i);
    let lab = __label_line(line, ":");
    if lab == null {
      vec.push(kept_ir, line)
    } else if __vec_has(used, lab) == 1 {
      vec.push(kept_ir, line)
    };
    i = i + 1
  };

  record[ name: ctx.name, lines: vec.to_array(kept_lines),
          ir: vec.to_array(kept_ir), temps: ctx.temps,
          argv: vec.to_array(ctx.argv),
          statics: vec.to_array(ctx.statics),
          decls: vec.to_array(ctx.decls),
          id: -1, file_id: -1, line: 0, col: 0, params: 0 ]
};

;; fn 记录要在 finish() 的五字段上追加 id/file_id/line/col/params。
;; nblang 的 record 字段集构造时固定、之后不能加字段，所以单独造一个新的
;; record（stage0 是直接往 dict 里塞键）。
let __fn_record = lmb (let base<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, let fn_id<int>, let file_id<int>, let line<int>, let col<int>,
                       let params<int>)<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]> {
  record[ name: base.name, lines: base.lines, ir: base.ir,
          temps: base.temps, argv: base.argv,
          statics: base.statics, decls: base.decls, id: fn_id,
          file_id: file_id, line: line, col: col, params: params ]
};

;; ═══════════════════════════════════════════════════════════════════════
;; 降级器的模块级状态（stage0 Lowerer 的部分字段）
;; ═══════════════════════════════════════════════════════════════════════
;; module        —— modules.resolve 排好的模块记录（只读 name/file_id/
;;                  ast.statements/exports 四样，见文件头）；
;; glue          —— 本模块生成的 glue 行（07 §8），按生成顺序；
;; fns           —— 本模块的闭包函数，按遇到顺序（id 递增）；
;; next_fn       —— 跨模块连续的函数编号（09 §3：一个模块内递增，再按模块
;;                  初始化顺序跨模块递增）；
;; next_value    —— 匿名 c_bind_value 的 getter 编号（_tmp0, _tmp1, …）；
;; glue_indices  —— (line,col) → <idx>，07 §8 的"按源码位置编号"；
;; value_symbols —— getter 名 → record[symbol, ret]，同名不同符号要加后缀；
;; here_line/col —— 当前语句位置，供 __emit_here（stage0 self.here）；
;; release      —— 09 §6.1 的构建模式：1 = 不生成 nb_set_here 插桩。
let __lowerer = lmb (let module_name<str>, let module_file_id<int>,
                     let module_exports<arr<str>>, let fn_start<int>,
                     let release<int>, let exports<map<str,arr<str>>>,
                     let exports_direct<map<str,map<str,str>>>,
                     let field_types<map<str,int>>,
                     let export_fn<map<str,map<str,str>>>,
                     let export_sym<map<str,map<str,str>>>,
                     let export_specs<map<str,map<str,map<str,str>>>>,
                     let auto_types<map<str,arr<arr<str>>>>)
  <record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]> {
  record[ module_name: module_name, module_file_id: module_file_id,
          module_exports: module_exports,
          glue: vec.new(), fns: vec.new(),
          next_fn: fn_start, next_value: 0,
          last_specs: __empty_specs,
          globals: vec.new(), global_names: vec.new(),
          glue_indices: map.new(), value_symbols: map.new(),
          ;; v3.39 模块字段定址（09 §5.5）：module_refs 记"哪些绑定是
          ;; import(...) 的结果"；export_index 是跨模块共享的
          ;; 模块名 → exports 数组（依赖在前，所以总能查到）。
          ;; v3.48 exports_direct：模块名 → (export 名 → c_bind_func 的 glue)，
          ;; 供 `mod.f(...)` 在调用点直调（绕过模块字段取值与闭包分派）。
          export_index: exports, export_direct: exports_direct,
          field_types: field_types, export_fn: export_fn,
          export_sym: export_sym, export_specs: export_specs,
          auto_types: auto_types,
          last_glue: null, last_bind_sym: null, last_lambda: -1,
          here_line: 1, here_col: 1, release: release, lambdas: 0 ]
};

;; ═══════════════════════════════════════════════════════════════════════
;; 作用域与名字解析（stage0 Lowerer.declare / emit_defs / lookup /
;; resolve_symbol / load_entry）
;; ═══════════════════════════════════════════════════════════════════════

;; 当前词法块（scopes 栈顶）。
let __top_frame = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]> {
  vec.get(ctx.scopes, vec.len(ctx.scopes) - 1)
};

;; 登记一个 let/var；值正好是 c_bind_value 时，这个名字变成"动态读取"项
;; （07 §8：不占槽位，每次读到都调一次零参 getter）。
;; 典型例子：std/core/array 的 filled = c_bind_func(...) 是普通槽位；而
;; `let errno = c_bind_value("nb_errno", int);` 这种才会走 getter 分支。
let __declare = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let frame<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>,  let name<str>,  let frozen<int>,  let value_node<Node>)<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]> {
  ;; import("m") 的绑定：记住它指向哪个模块，字段访问可以定址。
  var imp<str> = "";
  if value_node.k == ast.K_IMPORT { imp = value_node.module };
  if value_node.k == ast.K_BIND_VALUE {
    let key = string.format("{}_{}", [mangle(st.module_name), name]);
    let getter = __value_getter(st, key, value_node.symbol, value_node.ret);
    return __frame_declare(frame, name, 1, getter, imp, null)
  };
  __frame_declare(frame, name, frozen, null, imp, null)
};

;; ── 09 §2（v3.36）的帧优化 ────────────────────────────────────────────
;; 槽位名与冻结位是**编译期**静态表，运行期不分配：一次自举有几千万次
;; 建块，原来每次都要 strlen + 为每个槽造一个 NbStr（见 spec/09 §2）。
;; c_bind_value 的动态项（idx = -1）没有槽位，跳过。
;;
;; 两个表在 C 里是函数内的 static const 数组，一次性初始化，块执行时零开销。
let __table = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let frame<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>)<record[names:str, frozen:str]> {
  let idx = ctx.tables;
  ctx.tables = ctx.tables + 1;
  let names = array.filled(frame.count, "");
  let frozen = array.filled(frame.count, "0");
  let entries = vec.to_array(frame.entries);
  var i = 0;
  while i < array.len(entries) {
    let entry = array.at(entries, i);
    if entry.idx >= 0 {
      array.set_at(names, entry.idx, __cstr(entry.name));
      if entry.frozen == 1 { array.set_at(frozen, entry.idx, "1") }
    };
    i = i + 1
  };
  let nm = string.format("nbx_nm_{}", [idx]);
  let fr = string.format("nbx_fr_{}", [idx]);
  vec.push(ctx.statics,
           string.format("static const char *const {}[] = {{{}}};",
                         [nm, string.join(names, ", ")]));
  vec.push(ctx.statics,
           string.format("static const uint8_t {}[] = {{{}}};",
                         [fr, string.join(frozen, ", ")]));
  record[ names: nm, frozen: fr ]
};

;; 本地化块用的空作用域：只为保持 depth 编号（槽位都在 C 局部变量里）。
let __local_scope = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let parent<str>)<record[c:str, ir:str]> {
  let idx = ctx.stacked;
  ctx.stacked = ctx.stacked + 1;
  let scope = string.format("nbx_sc_{}", [idx]);
  vec.push(ctx.decls, string.format("NScope {};", [scope]));
  record[ c: string.format("nb_scope_stack(&{}, {}, NULL, 0, NULL, NULL)",
                           [scope, parent]),
          ir: string.format("scope_stack {} 0", [parent]) ]
};

;; 不逃逸的作用域放 C 栈上：函数头的自动变量（NScope + 槽位数组）。
let __stack_scope = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let count<int>)<record[scope:str, slots:str]> {
  let idx = ctx.stacked;
  ctx.stacked = ctx.stacked + 1;
  let scope = string.format("nbx_sc_{}", [idx]);
  let slots = string.format("nbx_sl_{}", [idx]);
  vec.push(ctx.decls, string.format("NScope {};", [scope]));
  vec.push(ctx.decls, string.format("NbVal {}[{}];", [slots, count]));
  record[ scope: scope, slots: slots ]
};

;; 模块记录定址（v3.39，09 §5.5）：recv 是不是"某个模块的记录"？
;;   * import("m").f        —— 直接对 import 取字段；
;;   * let m = import("m")  —— 绑定项记着 imp（只认 `let`：`var` 可能被改写）。
;; 返回值带 found 标志而不是 null：record 是引用值，`!= null` 会 panic
;; `use is`（null 不是引用值，不能用来比较 record）。
let __module_of = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let recv<Node>)<record[found:int, module:str]> {
  if recv.k == ast.K_IMPORT { return record[ found: 1, module: recv.module ] };
  if recv.k == ast.K_SYM {
    let found = __lookup(ctx, recv.name);
    if found.found == 0 { return record[ found: 0, module: "" ] };
    let entry = found.entry;
    if entry.imp == "" { return record[ found: 0, module: "" ] };
    if entry.frozen != 1 { return record[ found: 0, module: "" ] };
    return record[ found: 1, module: entry.imp ]
  };
  record[ found: 0, module: "" ]
};

;; exports 数组里 name 的下标（= 模块记录里的字段下标）；没有则 -1。
let __export_at = lmb (let exports<arr<str>>, let name<str>)<int> {
  var i<int> = 0;
  while i < array.len(exports) {
    if array.at(exports, i) == name { return i };
    i = i + 1
  };
  -1
};

;; 一个调用点的字段下标缓存：record 的字段顺序一旦建好就不变，同一处访问
;; （模块记录尤其如此）几乎总是命中同一个下标，省掉一次线性扫描。
let __field_cache = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>)<str> {
  let n = ctx.caches;
  ctx.caches = n + 1;
  let name = string.format("nbx_fc_{}", [n]);
  vec.push(ctx.statics, string.format("static int64_t {} = -1;", [name]));
  name
};

;; 字符串字面量：函数内 static NbStr，求值只写 tag + 指针（str 不可变）。
let __literal = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let data<str>)<str> {
  let name = string.format("nbx_lit_{}", [ctx.lits]);
  ctx.lits = ctx.lits + 1;
  vec.push(ctx.statics,
           string.format("static NbStr {} = {{(char *){}, {}}};",
                         [name, __cstr(data), array.len(data)]));
  name
};

;; 记录形状描述符（v3.43，09 §5.12）：字段名与长度放编译期静态表，对象只存
;; 字段值（NbRec = {shape*, vals}）。每种形状一份静态描述符，函数内声明。
let __shape = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let names<arr<str>>, let frozen<int>)<str> {
  let idx = ctx.shapes;
  ctx.shapes = ctx.shapes + 1;
  let cd = string.format("nbx_shd_{}", [idx]);
  let n = array.len(names);
  if n == 0 {
    vec.push(ctx.statics,
             string.format("static const NbShape {} = {{0, NULL, NULL, {}}};",
                           [cd, frozen]));
    return cd
  };
  let cn = string.format("nbx_shn_{}", [idx]);
  let ck = string.format("nbx_shk_{}", [idx]);
  let nm = array.filled(n, "");
  let kl = array.filled(n, "");
  var i = 0;
  while i < n {
    let name = array.at(names, i);
    array.set_at(nm, i, __cstr(name));
    array.set_at(kl, i, string.format("{}", [array.len(name)]));
    i = i + 1
  };
  vec.push(ctx.statics,
           string.format("static const char *const {}[] = {{{}}};",
                         [cn, string.join(nm, ", ")]));
  vec.push(ctx.statics,
           string.format("static const int64_t {}[] = {{{}}};",
                         [ck, string.join(kl, ", ")]));
  vec.push(ctx.statics,
           string.format("static const NbShape {} = {{{}, {}, {}, {}}};",
                         [cd, n, cn, ck, frozen]));
  cd
};

;; 建作用域那一行：不逃逸且槽位不多 → 栈；否则 arena。
;; 返回值是 record[ c: C 表达式, ir: IR 行 ]。
let __scope_enter = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let frame<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, let parent<str>, let escape<int>)<record[c:str, ir:str]> {
  if frame.count == 0 {
    return record[
      c: string.format("nb_scope_new({}, 0, NULL, NULL)", [parent]),
      ir: string.format("scope_new {} 0", [parent]) ]
  };
  let tab = __table(ctx, frame);
  ;; 槽位太多也退回 arena：深递归时别把 C 栈吃掉（stage0 同一条阈值）。
  if escape == 1 or frame.count > 64 {
    return record[
      c: string.format("nb_scope_new({}, {}, {}, {})",
                       [parent, frame.count, tab.names, tab.frozen]),
      ir: string.format("scope_new {} {}", [parent, frame.count]) ]
  };
  let stk = __stack_scope(ctx, frame.count);
  record[
    c: string.format("nb_scope_stack(&{}, {}, {}, {}, {}, {})",
                     [stk.scope, parent, stk.slots, frame.count,
                      tab.names, tab.frozen]),
    ir: string.format("scope_stack {} {}", [parent, frame.count]) ]
};

;; 沿作用域链找名字，返回 record[entry, depth]；找不到 entry 是 null。
;; depth 是"从当前块往上跨几层"，闭包捕获的块也在这条 parent 链上
;; （09 §2：取槽位只需要一条规则）。
;; stage0 的 lookup(start_frame, name) 其实不用第一个参数（它从
;; self.ctx.scopes 找），这里省掉，只留 ctx。
let __lookup = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let name<str>)<record[found:int, entry:record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int], depth:int]> {
  var depth = 0;
  var i = vec.len(ctx.scopes) - 1;
  while i >= 0 {
    let frame = vec.get(ctx.scopes, i);
    let got = map.get(frame.table, name);
    if got is not null {
      return record[ found: 1, entry: got, depth: depth ]
    };
    i = i - 1;
    depth = depth + 1
  };
  record[ found: 0,
          entry: __entry("", 0, -1, null, "", null, [], null, 0),
          depth: 0 ]
};

;; Sym → (entry, depth)；找不到就是编译错误 `unbound: x`（01 §3.4/09 §2.1）。
;; 注意 stage0 的 messages.error(msg, loc) 带位置打印后由 nblc 汇总退 1；
;; stage1 的 diag.error_at 一步到位（打印 + 汇总 + 退 1），stderr 文本相同。
;; 文件名是**模块名**（04 §1），stage1 的 AST 节点不带 file，所以取
;; st.module_name（stage0 的 node.file 也就是 info.display = 模块名）。
let __resolve_symbol = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, name:str]>)<record[found:int, entry:record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int], depth:int]> {
  let found = __lookup(ctx, node.name);
  if found.found == 0 {
    diag.error_at(st.module_name, node.line, node.col,
                  string.format("unbound: {}", [node.name]))
  };
  found
};

;; 读一个名字的值（stage0 load_entry）：
;;   * 普通槽位：不产生语句，直接内联成 nb_slot_get(cur, depth, idx)（原子）；
;;   * c_bind_value：产生一条 `tN = getter();` 并返回 Temp。
let __load_entry = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>, let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let entry<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, let depth<int>)<record[kind:str, c:str, ir:str, ty:int]> {
  if entry.idx < 0 {
    let temp = __new_temp(ctx);
    __emit(ctx, string.format("{} = {}();", [temp, entry.getter]),
           string.format("{} = {}", [temp, entry.getter]));
    __temp_value(temp)
  } else if entry.local != null {
    if entry.checked == 1 {
      __atom(entry.local,
             string.format("slot_get {} {}", [depth, entry.idx]))
    } else {
      __atom(string.format("nbx_lget(&{}, {})",
                           [entry.local, __cstr(entry.name)]),
             string.format("slot_get {} {}", [depth, entry.idx]))
    }
  } else {
    ;; 下标来自帧表，编译期保证 0 <= idx < n，所以走免检变体（09 §2）。
    __atom(string.format("nbx_sget(cur, {}, {})", [depth, entry.idx]),
           string.format("slot_get {} {}", [depth, entry.idx]))
  }
};

;; ═══════════════════════════════════════════════════════════════════════
;; c_bind_* 的 <idx>：按源码位置（行、列）升序（07 §8）
;; ═══════════════════════════════════════════════════════════════════════
;; stage0 用 dataclass 反射递归遍历 + id(node) 做键。nblang 没有反射、也没有
;; 可比较的节点身份，所以改成：
;;   1. 按 04 §2 的节点表**手写**一份遍历（顺序无所谓，反正最后要按位置排）；
;;   2. 键用 "line:col"（每个绑定的起始 token 位置唯一），值就是 <idx>。
;; 遍历顺序与 stage0 的字段声明顺序不必一致：排序键是 (line,col)，同一位置
;; 不会有第二个绑定。

;; 节点的位置键。line/col 是 int，format 出来就是十进制。
let __pos_key = lmb (let node<T>)<str> {
  string.format("{}:{}", [node.line, node.col])
};

;; 递归遍历一个节点：自己（若是绑定形式）+ 所有子节点。
;; 叶子（Int/Float/Str/Null/Sym/Wild/Break/Continue/Import/BindValue/BindAlloc）
;; 没有子节点，else 分支留空即可。
;; 注意 Param / RecField **没有 k 字段**（04 §2 的辅助 record），所以遍历
;; Lambda.params 与 Record.fields 时只往深处走 .value，绝不把 Param/RecField
;; 本身当节点传进来（否则访问 node.k 会 nb_field panic）。
let __walk_node = lmb (let node<Node?>,  let out<vec<Node>>)<null> {
  if node is null { return null };
  if __is_bind_kind(node.k) == 1 { vec.push(out, node) };
  if node.k == ast.K_CALL {
    __walk_node(node.callee, out);
    __walk_list(node.args, out)
  } else if node.k == ast.K_INDEX {
    __walk_node(node.recv, out);
    __walk_node(node.index, out)
  } else if node.k == ast.K_FIELD {
    __walk_node(node.recv, out)
  } else if node.k == ast.K_UNARY {
    __walk_node(node.x, out)
  } else if node.k == ast.K_BINARY or node.k == ast.K_LOGICAL or node.k == ast.K_COMPARE {
    __walk_node(node.l, out);
    __walk_node(node.r, out)
  } else if node.k == ast.K_BLOCK {
    __walk_list(node.body, out)
  } else if node.k == ast.K_IF {
    __walk_node(node.cond, out);
    __walk_node(node.then, out);
    __walk_node(node.els, out)
  } else if node.k == ast.K_WHILE {
    __walk_node(node.cond, out);
    __walk_node(node.body, out)
  } else if node.k == ast.K_FOR {
    __walk_node(node.iter, out);
    __walk_node(node.body, out)
  } else if node.k == ast.K_MATCH {
    __walk_node(node.subject, out);
    let arms = node.arms;
    var i = 0;
    while i < array.len(arms) {
      let arm = array.at(arms, i);
      __walk_node(arm.pattern, out);
      __walk_node(arm.guard, out);
      __walk_node(arm.body, out);
      i = i + 1
    }
  } else if node.k == ast.K_LAMBDA {
    __walk_node(node.body, out)
  } else if node.k == ast.K_RECORD {
    let fields = node.fields;
    var i = 0;
    while i < array.len(fields) {
      __walk_node(array.at(fields, i).value, out);
      i = i + 1
    }
  } else if node.k == ast.K_ARRAY {
    __walk_list(node.elements, out)
  } else if node.k == ast.K_LET or node.k == ast.K_VAR {
    __walk_node(node.value, out)
  } else if node.k == ast.K_ASSIGN {
    __walk_node(node.target, out);
    __walk_node(node.value, out)
  } else if node.k == ast.K_RETURN {
    __walk_node(node.value, out)
  } else if node.k == ast.K_EXPR_STMT {
    __walk_node(node.expr, out)
  } else {
    null
  }
};

let __walk_list = lmb (let items<arr<Node>>,  let out<vec<Node>>)<null> {
  var i = 0;
  while i < array.len(items) {
    __walk_node(array.at(items, i), out);
    i = i + 1
  }
};

;; 排序判据：(line, col) 升序。
let __node_before = lmb (let a<Node>,  let b<Node>)<int> {
  if a.line != b.line { return a.line < b.line };
  a.col < b.col
};

;; 手写稳定插入排序（nblang 没有 sort）。稳定性靠"严格小于才后移"：
;; 相等元素不前移，顺序保持插入序——与 stage0 的 list.sort 稳定一致。
let __index_bindings = lmb (let stmts<arr<Node>>)<map<str,int>> {
  let collected = vec.new();
  __walk_list(stmts, collected);
  let nodes = vec.to_array(collected);
  var i = 1;
  while i < array.len(nodes) {
    let key = array.at(nodes, i);
    var j = i - 1;
    while j >= 0 and __node_before(key, array.at(nodes, j)) == 1 {
      array.set_at(nodes, j + 1, array.at(nodes, j));
      j = j - 1
    };
    array.set_at(nodes, j + 1, key);
    i = i + 1
  };
  let positions = map.new();
  i = 0;
  while i < array.len(nodes) {
    map.put(positions, __pos_key(array.at(nodes, i)), i);
    i = i + 1
  };
  positions
};

;; ═══════════════════════════════════════════════════════════════════════
;; 语句降级（stage0 Lowerer.lower_stmt / jump_loop / lower_assign）
;; ═══════════════════════════════════════════════════════════════════════

;; 模块整体降级（stage0 Lowerer.lower_module）。顺序必须逐行照抄：
;;   1. 先给 c_bind_* 编 <idx>（按源码位置）；
;;   2. 顶层 let/var 先全部登记（建槽在块入口，前向引用才是 uninitialized）；
;;   3. init 函数：scope_new → (void)cur → 全部 slot_def → 逐条语句；
;;   4. 模块记录：exports 逐个 nb_rec_key/nb_rec_put，再赋给 nb_mod_*；
;;   5. finish() 删未使用标签，拼出 module record。
let __lower_module = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let stmts<arr<Node>>)<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]> {
  ;; 先收集本模块命名类型集，供泛型有限标量约束特化使用。
  var csi = 0;
  while csi < array.len(stmts) {
    let cs = array.at(stmts, csi);
    if cs.k == ast.K_TYPE_ALIAS {
      let cta = cs;
      let cty = cta.type;
      if cty.name == "__typeset" {
        let cnames<vec<str>> = vec.new();
        var cok = 1;
        var cai = 0;
        while cai < array.len(cty.args) {
          let can = array.at(cty.args, cai);
          let cnm = can.name;
          if can.nullable == 0 and (cnm == "int" or cnm == "float" or cnm == "str") {
            vec.push(cnames, cnm)
          } else {
            cok = 0
          };
          cai = cai + 1
        };
        if cok == 1 and vec.len(cnames) > 0 {
          map.put(__concept_dom, cta.name, vec.to_array(cnames))
        }
      }
    };
    csi = csi + 1
  };
  st.glue_indices = __index_bindings(stmts);

  let frame = __frame_new();
  ;; v3.52：模块顶层绑定（含 var）放文件级 C 全局变量，函数里读模块绑定
  ;; 不再走 env 槽位（nbx_sget depth>0），模块 init 也直接写全局。
  frame.local_prefix = string.format("nbx_g_{}",
                                     [mangle(st.module_name)]);
  var i = 0;
  while i < array.len(stmts) {
    let stmt = array.at(stmts, i);
    if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
      ;; isinstance(stmt, Let) 就是"是不是 let"：k 字符串比较给 0/1。
      __declare(st, frame, stmt.name, stmt.k == ast.K_LET, stmt.value)
    };
    i = i + 1
  };
  let mentries = vec.to_array(frame.entries);
  var mi = 0;
  while mi < array.len(mentries) {
    let me = array.at(mentries, mi);
    if me.local != null {
      vec.push(st.globals,
               string.format("static NbVal {} = {{NB_TAG_UNINIT, {{0}}}};",
                             [me.local]));
      vec.push(st.global_names, me.local)
    };
    mi = mi + 1
  };

  let ctx = __ctx_new(string.format("init_{}", [mangle(st.module_name)]));
  vec.push(ctx.scopes, frame);
  ;; 模块作用域一定可能被闭包捕获（顶层 lmb 的 env 就是它）→ 走 arena。
  let enter = __scope_enter(ctx, frame, "NULL", 1);
  __emit(ctx, string.format("NScope *cur = {};", [enter.c]), enter.ir);
  ;; stage0 在函数体开头固定写一行 (void)cur：nblang 的 init 可能一条语句
  ;; 都没有，没有它 C 会报 unused variable（09 §10 第 8 条要求无 warning）。
  __emit(ctx, "(void)cur;", "(void)cur");
  i = 0;
  while i < array.len(stmts) {
    __lower_stmt(st, ctx, array.at(stmts, i));
    i = i + 1
  };

  ;; 模块记录 = export 列出的名字 → 值（09 §7：import 降级成对 nb_mod_* 的
  ;; 引用，模块记录本身是个静态值）。
  let record_name = __new_temp(ctx);
  let exports = st.module_exports;
  let mod_direct = map.new();
  let mod_fn = map.new();
  let mod_sym = map.new();
  let mod_specs<map<str,map<str,str>>> = map.new();
  ;; 模块记录是不可变快照（v3.48）：shape 带 frozen=1，写字段运行期 panic。
  let shape = __shape(ctx, exports, 1);
  __emit(ctx,
         string.format("{} = nb_rec_new_shape_u(&{});",
                       [record_name, shape]),
         string.format("{} = rec_new {}",
                       [record_name, array.len(exports)]));
  i = 0;
  while i < array.len(exports) {
    let name = array.at(exports, i);
    let found = __lookup(ctx, name);
    if found.found == 0 {
      __emit(ctx,
             string.format("nbx_rec_put_u({}, {}, nb_null());",
                           [record_name, i]),
             string.format("{} rec_put {} null", [record_name, i]));
      i = i + 1;
      continue
    };
    if found.entry.direct != null {
      map.put(mod_direct, name, found.entry.direct)
    };
    if found.entry.fn_id >= 0 {
      map.put(mod_fn, name, string.format("fn_{}", [found.entry.fn_id]))
    } else if found.entry.fn_ref != null {
      map.put(mod_fn, name, found.entry.fn_ref)
    };
    if found.entry.cb_sym != null {
      map.put(mod_sym, name, found.entry.cb_sym)
    };
    if map.len(found.entry.fn_specs) > 0 {
      map.put(mod_specs, name, found.entry.fn_specs)
    };
    let value = __load_entry(st, ctx, found.entry, found.depth);
    __emit(ctx,
           string.format("nbx_rec_put_u({}, {}, {});",
                         [record_name, i, __c_of(value)]),
           string.format("{} rec_put {} {}",
                         [record_name, i, __ir_of(value)]));
    i = i + 1
  };
  ;; 后面的模块要靠这张表把 `m.f` 定址成 nb_rec_at(rec, k)。
  map.put(st.export_index, st.module_name, exports);
  map.put(st.export_direct, st.module_name, mod_direct);
  map.put(st.export_fn, st.module_name, mod_fn);
  map.put(st.export_sym, st.module_name, mod_sym);
  map.put(st.export_specs, st.module_name, mod_specs);
  let global_name = string.format("nb_mod_{}", [mangle(st.module_name)]);
  __emit(ctx, string.format("{} = {};", [global_name, record_name]),
         string.format("{} = {}", [global_name, record_name]));
  __emit(ctx, string.format("return {};", [record_name]),
         string.format("ret {}", [record_name]));

  record[ name: st.module_name, mangled: mangle(st.module_name),
          file_id: st.module_file_id, init: __finish(ctx),
          fns: vec.to_array(st.fns), glue: vec.to_array(st.glue),
          globals: vec.to_array(st.globals),
          global_names: vec.to_array(st.global_names) ]
};

;; 单条语句（stage0 lower_stmt）。每条语句（含模块顶层）先写一行 nb_set_here；
;; 表达式内部不插桩（09 §6：a[f(x)] 崩了报的是整条语句的位置）。
let __lower_stmt = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let stmt<Node>)<null> {
  st.here_line = stmt.line;
  st.here_col = stmt.col;
  __emit_here(st, ctx);
  if stmt.k == ast.K_ENUM_DECL { return null };
  if stmt.k == ast.K_TYPE_ALIAS { return null };
  if stmt.k == ast.K_TRAIT_DECL { return null };
  if stmt.k == ast.K_IMPL_DECL {
    let im_rows = map.get(st.auto_types, string.format("im:{}:{}:{}", [st.module_name, stmt.line, stmt.col]));
    if im_rows is not null and array.len(im_rows) > 0 {
      let tnm = array.at(array.at(im_rows, 0), 0);
      let is_gen_im = array.len(string.bytes(tnm)) >= 3 and string.slice(tnm, 0, 3) == "@g:";
      var mi = 0;
      while mi < array.len(stmt.methods) {
        let m = array.at(stmt.methods, mi);
        let mv = m.value;
        if mv.k == ast.K_LAMBDA {
          let ikey = string.format("{}:{}:{}", [stmt.trait_name, tnm, m.name]);
          if is_gen_im {
            map.put(__gen_impl_defs, ikey, record[
              trait_name: stmt.trait_name,
              t_params: stmt.target_params,
              target: stmt.target,
              mv: mv
            ])
          } else {
            let made = __lower_lambda_one(st, ctx, mv, [], 0);
            map.put(__impl_fns, ikey, string.format("fn_{}", [made.id]))
          }
        };
        mi = mi + 1
      }
    };
    return null
  };
  if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
    let frame = __top_frame(ctx);
    let entry = map.get(frame.table, stmt.name);
    if entry is null {
      diag.panic(string.format("binding '{}' not declared", [stmt.name]))
    };
    ;; c_bind_value：绑定本身不产生代码，读取点才调 getter（07 §8）。
    if entry.idx >= 0 {
      if entry.stack_rec == 1 {
        let lv = stmt.value;
        if lv.k == ast.K_RECORD {
        let vals = vec.new();
        var sfi = 0;
        while sfi < array.len(lv.fields) {
          vec.push(vals, __lower_expr(st, ctx,
                                      array.at(lv.fields, sfi).value));
          sfi = sfi + 1
        };
        var vals_c = "NULL";
        if entry.stack_n > 0 {
          vals_c = string.format("{}_v", [entry.local])
        };
        __emit(ctx,
               string.format("{}_r.shape = &{}; {}_r.vals = {};",
                             [entry.local, entry.stack_shape,
                              entry.local, vals_c]),
               string.format("stack_rec_new {} {}", [entry.local,
                                                     entry.stack_n]));
        sfi = 0;
        while sfi < vec.len(vals) {
          __emit(ctx,
                 string.format("{}_r.vals[{}] = {};",
                               [entry.local, sfi, __c_of(vec.get(vals, sfi))]),
                 string.format("stack_rec_put {} {} {}", [entry.local, sfi,
                                                         __ir_of(vec.get(vals, sfi))]));
          sfi = sfi + 1
        };
        __emit(ctx,
               string.format("{} = nbx_rec_val(&{}_r);",
                             [entry.local, entry.local]),
               string.format("slot_set 0 {} stack_rec", [entry.idx]));
        entry.checked = 1;
        return null
        }
      };
      if entry.stack_rec == 2 {
        let lv = stmt.value;
        if lv.k == ast.K_CALL and array.len(lv.args) == 1 {
          let ov = __lower_expr(st, ctx, array.at(lv.args, 0));
          __emit(ctx,
                 string.format("{}_r.shape = &{}; {}_r.vals = {}_v;",
                               [entry.local, entry.stack_shape,
                                entry.local, entry.local]),
                 string.format("stack_rec_new {} 2", [entry.local]));
          __emit(ctx,
                 string.format("{}_r.vals[0] = nb_int(1);", [entry.local]),
                 string.format("stack_rec_put {} 0 1", [entry.local]));
          __emit(ctx,
                 string.format("{}_r.vals[1] = {};",
                               [entry.local, __c_of(ov)]),
                 string.format("stack_rec_put {} 1 {}",
                               [entry.local, __ir_of(ov)]));
          __emit(ctx,
                 string.format("{} = nbx_rec_val(&{}_r);",
                               [entry.local, entry.local]),
                 string.format("slot_set 0 {} stack_opt_some", [entry.idx]));
          entry.checked = 1;
          return null
        }
      };
      if entry.stack_rec == 3 {
        __emit(ctx,
               string.format("{}_r.shape = &{}; {}_r.vals = {}_v;",
                             [entry.local, entry.stack_shape,
                              entry.local, entry.local]),
               string.format("stack_rec_new {} 1", [entry.local]));
        __emit(ctx,
               string.format("{}_r.vals[0] = nb_int(0);", [entry.local]),
               string.format("stack_rec_put {} 0 0", [entry.local]));
        __emit(ctx,
               string.format("{} = nbx_rec_val(&{}_r);",
                             [entry.local, entry.local]),
               string.format("slot_set 0 {} stack_opt_none", [entry.idx]));
        entry.checked = 1;
        return null
      };
      if entry.stack_rec == 4 or entry.stack_rec == 5 {
        let lv = stmt.value;
        if lv.k == ast.K_CALL and array.len(lv.args) == 1 {
          let rv = __lower_expr(st, ctx, array.at(lv.args, 0));
          var rtag = 0;
          if entry.stack_rec == 5 { rtag = 1 };
          __emit(ctx,
                 string.format("{}_r.shape = &{}; {}_r.vals = {}_v;",
                               [entry.local, entry.stack_shape,
                                entry.local, entry.local]),
                 string.format("stack_rec_new {} 2", [entry.local]));
          __emit(ctx,
                 string.format("{}_r.vals[0] = nb_int({});", [entry.local, rtag]),
                 string.format("stack_rec_put {} 0 {}", [entry.local, rtag]));
          __emit(ctx,
                 string.format("{}_r.vals[1] = {};",
                               [entry.local, __c_of(rv)]),
                 string.format("stack_rec_put {} 1 {}",
                               [entry.local, __ir_of(rv)]));
          __emit(ctx,
                 string.format("{} = nbx_rec_val(&{}_r);",
                               [entry.local, entry.local]),
                 string.format("slot_set 0 {} stack_res", [entry.idx]));
          entry.checked = 1;
          return null
        }
      };
      if entry.unbox > 0 {
        let tval = __lower_typed(st, ctx, stmt.value);
        var cval = "";
        if entry.unbox == 1 { cval = __coerce_i(tval) } else {
          cval = __coerce_f(tval)
        };
        __emit(ctx, string.format("{} = {};", [entry.local, cval]),
               string.format("slot_set 0 {} {}", [entry.idx, __ir_of(tval)]));
        entry.checked = 1;
        return null
      };
      let value = __lower_expr(st, ctx, stmt.value);
      ;; 新槽位刚分配（UNINIT），不可能触发 frozen 检查 —— 免检写。
      if entry.local != null {
        __emit(ctx,
               string.format("{} = {};", [entry.local, __c_of(value)]),
               string.format("slot_set 0 {} {}",
                             [entry.idx, __ir_of(value)]))
      } else {
        __emit(ctx,
               string.format("nbx_sset(cur, 0, {}, {});",
                             [entry.idx, __c_of(value)]),
               string.format("slot_set 0 {} {}",
                             [entry.idx, __ir_of(value)]))
      };
      ;; `let f = c_bind_func(...)`：记下 glue 名，调用点可以直调（v3.42）。
      if stmt.k == ast.K_LET {
        let lv = stmt.value;
        if lv.k == ast.K_BIND_FUNC {
          entry.direct = st.last_glue;
          if __all_value_params(lv) == 1 {
            if lv.ret == "value" or lv.symbol == "nb_set_at" {
              entry.cb_sym = st.last_bind_sym
            }
          }
        }
      };
      ;; v3.55：模块顶层 `let f = lmb ...` 记下函数编号，调用点直调。
      if stmt.k == ast.K_LET {
        let lv = stmt.value;
        if lv.k == ast.K_LAMBDA {
          if vec.len(ctx.scopes) == 1 {
            entry.fn_id = st.last_lambda;
            entry.fn_specs = st.last_specs;
            st.last_specs = __empty_specs
          }
        }
      };
      ;; v3.58：let 别名传播静态函数目标（同模块顶层函数 / 模块导出函数）。
      if stmt.k == ast.K_LET {
        if entry.fn_id < 0 and entry.fn_ref == null {
          let lv = stmt.value;
          let vspec_rows = map.get(st.auto_types, string.format("t:{}:{}:{}", [st.module_name, lv.line, lv.col]));
          if vspec_rows is null {
            if lv.k == ast.K_SYM {
              let vf = __lookup(ctx, lv.name);
              if vf.found == 1 {
                if vf.entry.fn_id >= 0 {
                  entry.fn_id = vf.entry.fn_id
                } else if vf.entry.fn_ref != null {
                  entry.fn_ref = vf.entry.fn_ref
                };
                if map.len(vf.entry.fn_specs) > 0 {
                  entry.fn_specs = vf.entry.fn_specs
                }
              }
            } else if lv.k == ast.K_FIELD {
              let slot = __module_of(st, ctx, lv.recv);
              if slot.found == 1 {
                let ftable = map.get(st.export_fn, slot.module);
                if ftable is not null {
                  let fref = map.get(ftable, lv.name);
                  if fref != null {
                    entry.fn_ref = fref
                  };
                  let stable = map.get(st.export_specs, slot.module);
                  if stable is not null {
                    let fspecs = map.get(stable, lv.name);
                    if fspecs is not null {
                      entry.fn_specs = fspecs
                    }
                  }
                }
              }
            }
          }
        }
      };
      ;; v3.49：`let r = record[...]` 或 `let a = r` 记下字段形状。
      ;; 只对 let（不可改写）成立；var 可能被赋成别的形状，不记。
      if stmt.k == ast.K_LET {
        var shape_names<arr<str>> = [];
        let lv = stmt.value;
        if lv.k == ast.K_RECORD {
          let names = vec.new();
          var fi = 0;
          while fi < array.len(lv.fields) {
            vec.push(names, array.at(lv.fields, fi).name);
            fi = fi + 1
          };
          shape_names = vec.to_array(names)
        } else if lv.k == ast.K_SYM {
          let vfound = __lookup(ctx, lv.name);
          if vfound.found == 1 {
            shape_names = vfound.entry.shape
          }
        };
        if array.len(shape_names) > 0 {
          entry.shape = shape_names
        }
      };
      ;; 本语句执行后该绑定一定已初始化（赋值在语句内部完成）；后续代码
      ;; 读它可直接读局部变量/全局，省掉 uninit 检查。初始化式里对自身的
      ;; 读取发生在这一行之前，仍然保留检查（panic_uninitialized）。
      if entry.local != null { entry.checked = 1 }
    };
    return null
  };
  if stmt.k == ast.K_ASSIGN {
    __lower_assign(st, ctx, stmt);
    return null
  };
  if stmt.k == ast.K_RETURN {
    let ok_key = string.format("ok:{}:{}:{}", [st.module_name, stmt.line, stmt.col]);
    let ok_rows = map.get(st.auto_types, ok_key);
    let lift_ok = if ok_rows is not null and array.len(ok_rows) > 0 { 1 } else { 0 };
    if stmt.value is null {
      if lift_ok == 1 {
        let rt_ok = __new_temp(ctx);
        __emit(ctx, string.format("{} = nb_rec_new(2);", [rt_ok]), "rec_new 2");
        __emit(ctx, string.format("nb_rec_key({}, 0, \"k\", 1);", [rt_ok]), "rec_key k");
        __emit(ctx, string.format("nb_rec_put({}, 0, nb_int(0LL));", [rt_ok]), "rec_put k 0");
        __emit(ctx, string.format("nb_rec_key({}, 1, \"value\", 5);", [rt_ok]), "rec_key value");
        __emit(ctx, string.format("nb_rec_put({}, 1, nb_null());", [rt_ok]), "rec_put value null");
        __emit(ctx, string.format("return {};", [rt_ok]), string.format("ret {}", [rt_ok]))
      } else if __cur_ret_unbox == 1 {
        __emit(ctx, "return 0LL;", "ret 0")
      } else if __cur_ret_unbox == 2 {
        __emit(ctx, "return 0.0;", "ret 0.0")
      } else {
        __emit(ctx, "return nb_null();", "ret null")
      }
    } else if lift_ok == 1 {
      let value = __lower_expr(st, ctx, stmt.value);
      let rt_ok = __new_temp(ctx);
      __emit(ctx, string.format("{} = nb_rec_new(2);", [rt_ok]), "rec_new 2");
      __emit(ctx, string.format("nb_rec_key({}, 0, \"k\", 1);", [rt_ok]), "rec_key k");
      __emit(ctx, string.format("nb_rec_put({}, 0, nb_int(0LL));", [rt_ok]), "rec_put k 0");
      __emit(ctx, string.format("nb_rec_key({}, 1, \"value\", 5);", [rt_ok]), "rec_key value");
      __emit(ctx, string.format("nb_rec_put({}, 1, {});", [rt_ok, __c_of(value)]),
             string.format("rec_put value {}", [__ir_of(value)]));
      __emit(ctx, string.format("return {};", [rt_ok]), string.format("ret {}", [rt_ok]))
    } else if __cur_ret_unbox == 1 {
      let tv = __lower_typed(st, ctx, stmt.value);
      __emit(ctx, string.format("return {};", [__coerce_i(tv)]),
             string.format("ret {}", [__ir_of(tv)]))
    } else if __cur_ret_unbox == 2 {
      let tv = __lower_typed(st, ctx, stmt.value);
      __emit(ctx, string.format("return {};", [__coerce_f(tv)]),
             string.format("ret {}", [__ir_of(tv)]))
    } else {
      let value = __lower_expr(st, ctx, stmt.value);
      __emit(ctx, string.format("return {};", [__c_of(value)]),
             string.format("ret {}", [__ir_of(value)]))
    };
    return null
  };
  if stmt.k == ast.K_BREAK {
    __jump_loop(ctx, 0);
    return null
  };
  if stmt.k == ast.K_CONTINUE {
    __jump_loop(ctx, 1);
    return null
  };
  if stmt.k == ast.K_EXPR_STMT {
    let value = __lower_expr(st, ctx, stmt.expr);
    ;; 语句位置的表达式值被丢弃：Temp 要写一行 (void) 消掉 -Wunused。
    ;; 原子（Sym/字面量/Import）没有临时变量，什么都不用写（stage0 同）。
    if __is_temp(value) == 1 or __needs_eval(value.c) == 1 {
      __emit(ctx, string.format("(void){};", [value.c]),
             string.format("drop {}", [value.ir]))
    };
    return null
  };
  diag.panic("unknown statement");
  null
};

;; break / continue（stage0 jump_loop）。生成代码是平铺的，跳出块不会自动
;; 恢复 cur，所以这里按"当前词法块到循环所在块"的层数逐层写回 save。
;; which：0 = break，1 = continue；循环记录见 __ctx_new 的 loops 说明。
let __jump_loop = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let which<int>)<null> {
  let loop = vec.get(ctx.loops, vec.len(ctx.loops) - 1);
  let label = if which == 0 { loop.brk } else { loop.cont };
  let save_depth = loop.save_depth;
  let saves = vec.to_array(ctx.saves_active);
  var index = array.len(saves) - 1;
  while index >= save_depth {
    let save = array.at(saves, index);
    __emit(ctx, string.format("cur = {};", [save]),
           string.format("cur = {}", [save]));
    index = index - 1
  };
  __emit(ctx, string.format("goto {};", [label]),
         string.format("goto {}", [label]))
};

;; 赋值语句（stage0 lower_assign）。三种目标：名字 / p.f / a[i]。
;; 名字目标先解析：c_bind_value 的绑定不能赋值（它是 getter，不是槽位）。
let __lower_assign = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let stmt<record[k:int, line:int, col:int, target:Node, value:Node]>)<null> {
  let target = stmt.target;
  if target.k == ast.K_SYM {
    let found = __resolve_symbol(st, ctx, target);
    if found.entry.idx < 0 {
      diag.error_at(st.module_name, target.line, target.col,
                    string.format("cannot assign to c_bind_value binding: {}",
                                  [target.name]))
    };
    ;; v3.59：去装箱局部变量的赋值路径。
    if found.entry.unbox > 0 and found.entry.local != null {
      if found.entry.frozen == 1 and found.entry.checked == 1 {
        let dummy = __lower_expr(st, ctx, stmt.value);
        if __is_temp(dummy) == 1 {
          __emit(ctx, string.format("(void){};", [dummy.c]),
                 string.format("drop {}", [dummy.ir]))
        };
        __emit(ctx,
               string.format("nb_panic_msg({});",
                             [__cstr(string.format("immutable: {}",
                                                   [target.name]))]),
               string.format("slot_set {} {} {}",
                             [found.depth, found.entry.idx, __ir_of(dummy)]));
        return null
      };
      let tval = __lower_typed(st, ctx, stmt.value);
      var cval = "";
      if found.entry.unbox == 1 { cval = __coerce_i(tval) } else {
        cval = __coerce_f(tval)
      };
      __emit(ctx, string.format("{} = {};", [found.entry.local, cval]),
             string.format("slot_set {} {} {}",
                           [found.depth, found.entry.idx, __ir_of(tval)]));
      found.entry.checked = 1;
      return null
    };
    let value = __lower_expr(st, ctx, stmt.value);
    ;; 给 `let` 赋值是**运行期** panic（panic_immutable 用例），所以 frozen
    ;; 槽位仍走带检查的版本；`var` 走免检写。
    if found.entry.local != null {
      if found.entry.frozen == 1 {
        __emit(ctx,
               string.format("nbx_lset_ro(&{}, {}, {});",
                             [found.entry.local, __c_of(value),
                              __cstr(target.name)]),
               string.format("slot_set {} {} {}",
                             [found.depth, found.entry.idx,
                              __ir_of(value)]))
      } else {
        __emit(ctx,
               string.format("{} = {};",
                             [found.entry.local, __c_of(value)]),
               string.format("slot_set {} {} {}",
                             [found.depth, found.entry.idx,
                              __ir_of(value)]))
      };
      return null
    };
    var setter = "nbx_sset";
    if found.entry.frozen == 1 { setter = "nb_slot_set" };
    __emit(ctx,
           string.format("{}(cur, {}, {}, {});",
                         [setter, found.depth, found.entry.idx, __c_of(value)]),
           string.format("slot_set {} {} {}",
                         [found.depth, found.entry.idx, __ir_of(value)]));
    return null
  };
  if target.k == ast.K_FIELD {
    let recv = __lower_expr(st, ctx, target.recv);
    let value = __lower_expr(st, ctx, stmt.value);
    if st.field_types is not null {
      let fkey = string.format("{}:{}:{}",
                               [st.module_name, target.line, target.col]);
      let fi = map.get(st.field_types, fkey);
      if fi != null {
        __emit(ctx,
               string.format("nbx_rec_set_at({}, {}, {});",
                             [__c_of(recv), fi, __c_of(value)]),
               string.format("rec_set {} {} {}",
                             [__ir_of(recv), fi, __ir_of(value)]));
        return null
      }
    };
    __emit(ctx,
           string.format("nb_set_field_c({}, {}, {}, {}, &{});",
                         [__c_of(recv), __cstr(target.name),
                          array.len(target.name), __c_of(value),
                          __field_cache(ctx)]),
           string.format("set_field {} {} {}",
                         [__ir_of(recv), target.name, __ir_of(value)]));
    return null
  };
  if target.k == ast.K_INDEX {
    let recv = __lower_expr(st, ctx, target.recv);
    let index = __lower_expr(st, ctx, target.index);
    let value = __lower_expr(st, ctx, stmt.value);
    __emit(ctx,
           string.format("nb_set_at({}, {}, {});",
                         [__c_of(recv), __c_of(index), __c_of(value)]),
           string.format("set_at {} {} {}",
                         [__ir_of(recv), __ir_of(index), __ir_of(value)]));
    return null
  };
  diag.panic("bad assignment target");
  null
};

;; ═══════════════════════════════════════════════════════════════════════
;; 表达式降级（stage0 Lowerer.lower_expr 的分派 + 简单表达式）
;; ═══════════════════════════════════════════════════════════════════════
;; 分派用 node.k 字符串比较（04 §2.1 的种类名）；访问某个字段之前先确认 k，
;; 否则 nb_field 会 panic（01 的记录字段语义）。顺序与 stage0 的 isinstance
;; 链一致：先字面量/符号，再运算，再调用/索引/成员，再复杂表达式，最后绑定。

let __lower_expr_box = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<record[kind:str, c:str, ir:str, ty:int]> {
  if node.k == ast.K_INT {
    ;; 原子：不分配临时变量，内联进使用处（09 §4）。
    return __atom(string.format("nb_int({})", [__c_int(node.val)]),
                  string.format("int {}", [node.val]))
  };
  if node.k == ast.K_FLOAT {
    return __atom(string.format("nb_float({})", [__c_float(node.val)]),
                  string.format("float {}", [__ir_float(node.val)]))
  };
  if node.k == ast.K_STR {
    ;; C 侧三字节八进制转义；-ir 侧是 04 §5.1 的 \xNN 形式（两边不同！）。
    return __atom(string.format("nb_str_ref(&{})", [__literal(ctx, node.val)]),
                  string.format("str {}", [lexer.escape_bytes(node.val)]))
  };
  if node.k == ast.K_NULL {
    return __atom("nb_null()", "null")
  };
  if node.k == ast.K_SYM {
    let found = __resolve_symbol(st, ctx, node);
    let vrows = map.get(st.auto_types, string.format("t:{}:{}:{}", [st.module_name, node.line, node.col]));
    if vrows is not null and map.len(found.entry.fn_specs) > 0 {
      let vr = vrows;
      let vparts<vec<str>> = vec.new();
      var vri = 0;
      while vri < array.len(vr) {
        let row = array.at(vr, vri);
        if array.len(row) > 0 { vec.push(vparts, array.at(row, 0)) };
        vri = vri + 1
      };
      let vkey = string.join(vec.to_array(vparts), ",");
      let spec = map.get(found.entry.fn_specs, vkey);
      if spec != null {
        let specname = spec;
        let baseval = __load_entry(st, ctx, found.entry, found.depth);
        let ctmp = __new_temp(ctx);
        __emit(ctx,
               string.format("{} = nb_closure_new((void *){}, ((NbClosure *)(({}).u.p))->env, -1);",
                             [ctmp, specname, __c_of(baseval)]),
               string.format("{} = closure_rebind {}", [ctmp, specname]));
        return __temp_value(ctmp)
      }
    };
    return __load_entry(st, ctx, found.entry, found.depth)
  };
  if node.k == ast.K_UNARY {
    let value = __lower_expr(st, ctx, node.x);
    return __emit_temp(ctx,
                       string.format("{}({})",
                                     [__unary_c(node.op), __c_of(value)]),
                       string.format("{} {}",
                                     [__unary_ir(node.op), __ir_of(value)]))
  };
  if node.k == ast.K_BINARY {
    ;; 左先右后（09 §5.4）。
    let left = __lower_expr(st, ctx, node.l);
    let right = __lower_expr(st, ctx, node.r);
    return __emit_temp(ctx,
                       string.format("{}({}, {})",
                                     [__binary_c(node.op), __c_of(left),
                                      __c_of(right)]),
                       string.format("{} {} {}",
                                     [__binary_ir(node.op), __ir_of(left),
                                      __ir_of(right)]))
  };
  if node.k == ast.K_COMPARE {
    return __lower_compare(st, ctx, node)
  };
  if node.k == ast.K_LOGICAL {
    return __lower_logical(st, ctx, node)
  };
  if node.k == ast.K_CALL {
    return __lower_call(st, ctx, node)
  };
  if node.k == ast.K_INDEX {
    let recv = __lower_expr(st, ctx, node.recv);
    let iv = __lower_typed(st, ctx, node.index);
    if iv.ty == 1 {
      return __emit_temp(ctx,
                         string.format("nbx_at_i({}, {})",
                                       [__c_of(recv), iv.c]),
                         string.format("at {} {}",
                                       [__ir_of(recv), iv.ir]))
    };
    let index = __box_value(iv);
    return __emit_temp(ctx,
                       string.format("nb_at({}, {})",
                                     [__c_of(recv), __c_of(index)]),
                       string.format("at {} {}",
                                     [__ir_of(recv), __ir_of(index)]))
  };
  if node.k == ast.K_FIELD {
    let recv = __lower_expr(st, ctx, node.recv);
    ;; 模块记录：字段下标 = 该模块 exports 里的位置，编译期就能定下来
    ;; （09 §5.5）。记录是静态全局、init 里按 export 顺序建字段，所以
    ;; `nbx_rec_at(rec, k)` 与 `nb_field_c` 语义相同，只省掉线性查找。
    let slot = __module_of(st, ctx, node.recv);
    var at = -1;
    if slot.found == 1 {
      let exports = map.get(st.export_index, slot.module);
      if exports is null {
        diag.panic("module exports missing from export_index")
      } else {
        at = __export_at(exports, node.name)
      }
    };
    if at >= 0 {
      let base_c = string.format("nbx_rec_at({}, {})", [__c_of(recv), at]);
      let vrows = map.get(st.auto_types, string.format("t:{}:{}:{}", [st.module_name, node.line, node.col]));
      if vrows is not null and slot.found == 1 {
        let stable = map.get(st.export_specs, slot.module);
        if stable is not null {
          let fspecs = map.get(stable, node.name);
          if fspecs is not null {
            let vr = vrows;
            let vparts<vec<str>> = vec.new();
            var vri = 0;
            while vri < array.len(vr) {
              let row = array.at(vr, vri);
              if array.len(row) > 0 { vec.push(vparts, array.at(row, 0)) };
              vri = vri + 1
            };
            let vkey = string.join(vec.to_array(vparts), ",");
            let spec = map.get(fspecs, vkey);
            if spec != null {
              let specname = spec;
              let ctmp = __new_temp(ctx);
              __emit(ctx,
                     string.format("{} = nb_closure_new((void *){}, ((NbClosure *)(({}).u.p))->env, -1);",
                                   [ctmp, specname, base_c]),
                     string.format("{} = closure_rebind {}", [ctmp, specname]));
              return __temp_value(ctmp)
            }
          }
        }
      };
      return __atom(base_c,
                    string.format("rec_at {} {}", [__ir_of(recv), at]))
    };
    ;; v3.53（T3）：类型推断给出接收者是具体 rec shape 时，字段下标编译期确定。
    if st.field_types is not null {
      let fkey = string.format("{}:{}:{}",
                               [st.module_name, node.line, node.col]);
      let fi = map.get(st.field_types, fkey);
      if fi != null {
        return __atom(string.format("nbx_rec_at({}, {})",
                                    [__c_of(recv), fi]),
                      string.format("rec_at {} {}", [__ir_of(recv), fi]))
      }
    };
    ;; v3.49：已知形状的 record（let r = record[...]）字段下标编译期确定。
    let rcv = node.recv;
    if rcv.k == ast.K_SYM {
      let rfound = __lookup(ctx, rcv.name);
      if rfound.found == 1 {
        let shp = rfound.entry.shape;
        if array.len(shp) > 0 {
          var at2 = -1;
          var si = 0;
          while si < array.len(shp) and at2 < 0 {
            if array.at(shp, si) == node.name { at2 = si };
            si = si + 1
          };
          if at2 >= 0 {
            return __atom(string.format("nbx_rec_at({}, {})",
                                        [__c_of(recv), at2]),
                          string.format("rec_at {} {}",
                                        [__ir_of(recv), at2]))
          }
        }
      }
    };
    return __emit_temp(ctx,
                       string.format("nb_field_c({}, {}, {}, &{})",
                                     [__c_of(recv), __cstr(node.name),
                                      array.len(node.name),
                                      __field_cache(ctx)]),
                       string.format("field {} {}",
                                     [__ir_of(recv), node.name]))
  };
  if node.k == ast.K_BLOCK {
    return __lower_block(st, ctx, node)
  };
  if node.k == ast.K_IF {
    return __lower_if(st, ctx, node)
  };
  if node.k == ast.K_WHILE {
    return __lower_while(st, ctx, node)
  };
  if node.k == ast.K_FOR {
    return __lower_for(st, ctx, node)
  };
  if node.k == ast.K_MATCH {
    return __lower_match(st, ctx, node)
  };
  if node.k == ast.K_LAMBDA {
    return __lower_lambda(st, ctx, node)
  };
  if node.k == ast.K_RECORD {
    return __lower_record(st, ctx, node)
  };
  if node.k == ast.K_ARRAY {
    return __lower_array(st, ctx, node)
  };
  ;; 六种带 <idx> 的绑定形式（stage0: isinstance(node, _BIND_TYPES)）。
  if __is_bind_kind(node.k) == 1 {
    return __lower_bind_func(st, ctx, node)
  };
  if node.k == ast.K_BIND_VALUE {
    ;; 匿名 c_bind_value：getter 名带 _tmpN 后缀，N 是本模块内的出现序。
    let key = string.format("{}_tmp{}",
                            [mangle(st.module_name), st.next_value]);
    st.next_value = st.next_value + 1;
    let getter = __value_getter(st, key, node.symbol, node.ret);
    let temp = __new_temp(ctx);
    __emit(ctx, string.format("{} = {}();", [temp, getter]),
           string.format("{} = {}", [temp, getter]));
    return __temp_value(temp)
  };
  if node.k == ast.K_IMPORT {
    ;; import("m") 降级成对静态模块记录 nb_mod_<mangled> 的引用（09 §7）。
    let mangled = mangle(node.module);
    return __atom(string.format("nb_mod_{}", [mangled]),
                  string.format("mod {}", [mangled]))
  };
  diag.panic("unknown expression");
  __atom("", "")
};

let __lower_typed_inner = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<record[kind:str, c:str, ir:str, ty:int]> {
  if node.k == ast.K_INT {
    return __atom_t(__c_int(node.val), string.format("int {}", [node.val]), 1)
  };
  if node.k == ast.K_FLOAT {
    return __atom_t(__c_float(node.val),
                    string.format("float {}", [__ir_float(node.val)]), 2)
  };
  if node.k == ast.K_SYM {
    let found = __resolve_symbol(st, ctx, node);
    let entry = found.entry;
    if entry.unbox > 0 and entry.local != null {
      var c = entry.local;
      if entry.checked == 0 {
        if entry.unbox == 1 {
          c = string.format("nbx_lget_i({}, 0, {})",
                            [entry.local, __cstr(entry.name)])
        } else {
          c = string.format("nbx_lget_f({}, 0, {})",
                            [entry.local, __cstr(entry.name)])
        }
      };
      return __atom_t(c,
                      string.format("slot_get {} {}", [found.depth, entry.idx]),
                      entry.unbox)
    };
    let vrows = map.get(st.auto_types, string.format("t:{}:{}:{}", [st.module_name, node.line, node.col]));
    if vrows is not null and map.len(entry.fn_specs) > 0 {
      let vr = vrows;
      let vparts<vec<str>> = vec.new();
      var vri = 0;
      while vri < array.len(vr) {
        let row = array.at(vr, vri);
        if array.len(row) > 0 { vec.push(vparts, array.at(row, 0)) };
        vri = vri + 1
      };
      let vkey = string.join(vec.to_array(vparts), ",");
      let spec = map.get(entry.fn_specs, vkey);
      if spec != null {
        let specname = spec;
        let baseval = __load_entry(st, ctx, entry, found.depth);
        let ctmp = __new_temp(ctx);
        __emit(ctx,
               string.format("{} = nb_closure_new((void *){}, ((NbClosure *)(({}).u.p))->env, -1);",
                             [ctmp, specname, __c_of(baseval)]),
               string.format("{} = closure_rebind {}", [ctmp, specname]));
        return __box_value(__temp_value(ctmp))
      }
    };
    return __box_value(__load_entry(st, ctx, entry, found.depth))
  };
  if node.k == ast.K_UNARY and node.op == "-" {
    let x = __lower_typed(st, ctx, node.x);
    if x.ty == 1 {
      return __atom_t(string.format("((int64_t)(0u - (uint64_t)({})))", [x.c]),
                      string.format("negate {}", [x.ir]), 1)
    };
    let xb = __box_value(x);
    return __emit_temp(ctx, string.format("nb_negate({})", [__c_of(xb)]),
                       string.format("negate {}", [__ir_of(xb)]))
  };
  if node.k == ast.K_BINARY {
    if node.op == "??" {
      let left = __lower_expr(st, ctx, node.l);
      let lval = __c_of(left);
      let co_key = string.format("co:{}:{}:{}", [st.module_name, node.line, node.col]);
      let co_rows = map.get(st.auto_types, co_key);
      var mode = "opt";
      if co_rows is not null and array.len(co_rows) > 0 {
        let r0 = array.at(co_rows, 0);
        if array.len(r0) > 0 { mode = array.at(r0, 0) }
      };
      let res = __new_temp(ctx);
      let lbl_else = __new_label(ctx);
      let lbl_end = __new_label(ctx);
      if mode == "res" {
        let kt = __new_temp(ctx);
        __emit(ctx, string.format("{} = nb_field({}, \"k\", 1);", [kt, lval]), "co_k");
        __emit(ctx, string.format("if ({}.u.i != 0LL) goto {};", [kt, lbl_else]), "co_br");
        __emit(ctx, string.format("{} = nb_field({}, \"value\", 5);", [res, lval]), "co_val")
      } else if mode == "null" {
        __emit(ctx, string.format("if ({}.tag == NB_TAG_NULL) goto {};", [lval, lbl_else]), "co_br");
        __emit(ctx, string.format("{} = {};", [res, lval]), "co_val")
      } else {
        let ht = __new_temp(ctx);
        __emit(ctx, string.format("{} = nb_field({}, \"has\", 3);", [ht, lval]), "co_has");
        __emit(ctx, string.format("if ({}.u.i == 0LL) goto {};", [ht, lbl_else]), "co_br");
        __emit(ctx, string.format("{} = nb_field({}, \"value\", 5);", [res, lval]), "co_val")
      };
      __emit(ctx, string.format("goto {};", [lbl_end]), "co_end");
      __emit(ctx, string.format("{}: ;", [lbl_else]), "co_else");
      if node.r.k == ast.K_RETURN {
        __lower_stmt(st, ctx, node.r)
      } else {
        let right = __lower_expr(st, ctx, node.r);
        __emit(ctx, string.format("{} = {};", [res, __c_of(right)]),
               string.format("{} = {}", [res, __ir_of(right)]))
      };
      __emit(ctx, string.format("{}: ;", [lbl_end]), "co_join");
      return __temp_value(res)
    };
    if node.op == "<|" {
      let left = __lower_expr(st, ctx, node.l);
      let right = __lower_expr(st, ctx, node.r);
      let sk_rows = map.get(st.auto_types, string.format("sk:{}:{}:{}", [st.module_name, node.line, node.col]));
      if sk_rows is not null and array.len(sk_rows) > 0 {
        let sk_row = array.at(sk_rows, 0);
        let sk_mode = array.at(sk_row, 0);
        let lval = __c_of(left);
        let rval = __c_of(right);
        if sk_mode == "vec" {
          __emit(ctx, string.format("nb_vec_push({}, {});", [lval, rval]),
                 string.format("vec_push {} {}", [__ir_of(left), __ir_of(right)]));
          return left
        };
        if sk_mode == "wire" {
          __emit(ctx, string.format("nb_wire_push({}, {});", [lval, rval]),
                 string.format("wire_push {} {}", [__ir_of(left), __ir_of(right)]));
          return left
        };
        if sk_mode == "trait" and array.len(sk_row) >= 2 {
          let tnm = array.at(sk_row, 1);
          let fn_t = map.get(__impl_fns, string.format("Sink:{}:push", [tnm]));
          if fn_t != null {
            let fn_target<str> = fn_t;
            let slot = __new_argv_slot(ctx, 2);
            __emit(ctx, string.format("{}[0] = {};", [slot, lval]),
                   string.format("{}[0] = {}", [slot, __ir_of(left)]));
            __emit(ctx, string.format("{}[1] = {};", [slot, rval]),
                   string.format("{}[1] = {}", [slot, __ir_of(right)]));
            let result = __new_temp(ctx);
            __emit(ctx, string.format("{} = {}(NULL, {}, 2);", [result, fn_target, slot]),
                   string.format("{} = tcall {} 2", [result, fn_target]));
            return __temp_value(result)
          }
        };
        if sk_mode == "set" {
          let stbl = map.get(st.export_fn, "std/core/set");
          if stbl is not null {
            let sfn = map.get(stbl, "add");
            if sfn != null {
              let fn_target<str> = sfn;
              let slot = __new_argv_slot(ctx, 2);
              __emit(ctx, string.format("{}[0] = {};", [slot, lval]),
                     string.format("{}[0] = {}", [slot, __ir_of(left)]));
              __emit(ctx, string.format("{}[1] = {};", [slot, rval]),
                     string.format("{}[1] = {}", [slot, __ir_of(right)]));
              let result = __new_temp(ctx);
              __emit(ctx, string.format("{} = {}(NULL, {}, 2);", [result, fn_target, slot]),
                     string.format("{} = tcall {} 2", [result, fn_target]));
              return left
            }
          };
          let mtbl = map.get(st.export_fn, "std/core/map");
          if mtbl is not null {
            let mfn = map.get(mtbl, "put_if_absent");
            if mfn != null {
              let fn_target<str> = mfn;
              let slot = __new_argv_slot(ctx, 3);
              __emit(ctx, string.format("{}[0] = {};", [slot, lval]),
                     string.format("{}[0] = {}", [slot, __ir_of(left)]));
              __emit(ctx, string.format("{}[1] = {};", [slot, rval]),
                     string.format("{}[1] = {}", [slot, __ir_of(right)]));
              __emit(ctx, string.format("{}[2] = nb_int(1);", [slot]),
                     string.format("{}[2] = 1", [slot]));
              let result = __new_temp(ctx);
              __emit(ctx, string.format("{} = {}(NULL, {}, 3);", [result, fn_target, slot]),
                     string.format("{} = tcall {} 3", [result, fn_target]));
              return left
            }
          }
        };
        if sk_mode == "flow" or sk_mode == "pure_flow" {
          let ftbl = map.get(st.export_fn, "std/core/flow");
          if ftbl is not null {
            let fname = if sk_mode == "pure_flow" { "pure_step" } else { "step" };
            let ffn = map.get(ftbl, fname);
            if ffn != null {
              let fn_target<str> = ffn;
              let slot = __new_argv_slot(ctx, 3);
              __emit(ctx, string.format("{}[0] = {};", [slot, lval]),
                     string.format("{}[0] = {}", [slot, __ir_of(left)]));
              __emit(ctx, string.format("{}[1] = nb_str(\"sink_step\", 9);", [slot]),
                     string.format("{}[1] = \"sink_step\"", [slot]));
              __emit(ctx, string.format("{}[2] = {};", [slot, rval]),
                     string.format("{}[2] = {}", [slot, __ir_of(right)]));
              let result = __new_temp(ctx);
              __emit(ctx, string.format("{} = {}(NULL, {}, 3);", [result, fn_target, slot]),
                     string.format("{} = tcall {} 3", [result, fn_target]));
              return __temp_value(result)
            }
          }
        }
      };
      diag.panic("unlowered '<|' sink operator")
    };
    let left = __lower_typed(st, ctx, node.l);
    let right = __lower_typed(st, ctx, node.r);
    let op = node.op;
    if left.ty == 1 and right.ty == 1
       and (op == "+" or op == "-" or op == "*") {
      var expr = "";
      if op == "+" {
        expr = string.format("((int64_t)((uint64_t)({}) + (uint64_t)({})))",
                             [left.c, right.c])
      } else if op == "-" {
        expr = string.format("((int64_t)((uint64_t)({}) - (uint64_t)({})))",
                             [left.c, right.c])
      } else {
        expr = string.format("((int64_t)((uint64_t)({}) * (uint64_t)({})))",
                             [left.c, right.c])
      };
      return __atom_t(expr, string.format("{} {} {}",
                                          [__binary_ir(op), left.ir,
                                           right.ir]), 1)
    };
    let lb = __box_value(left);
    let rb = __box_value(right);
    return __emit_temp(ctx,
                       string.format("{}({}, {})",
                                     [__binary_c(op), __c_of(lb), __c_of(rb)]),
                       string.format("{} {} {}",
                                     [__binary_ir(op), __ir_of(lb),
                                      __ir_of(rb)]))
  };
  if node.k == ast.K_COMPARE {
    let left = __lower_typed(st, ctx, node.l);
    let right = __lower_typed(st, ctx, node.r);
    let op = node.op;
    if (left.ty == 1 or right.ty == 1)
       and (op == "<" or op == "<=" or op == ">" or op == ">="
            or op == "==" or op == "!=") {
      if left.ty == 1 and right.ty == 1 {
        return __atom_t(string.format("((({}) {} ({})) ? 1LL : 0LL)",
                                      [left.c, op, right.c]),
                        string.format("{} {} {}",
                                      [__compare_ir(op), left.ir, right.ir]), 1)
      };
      var opc = 0;
      var swapc = 0;
      if op == "<" { opc = 0; swapc = 2 } else if op == "<=" {
        opc = 1; swapc = 3
      } else if op == ">" { opc = 2; swapc = 0 } else if op == ">=" {
        opc = 3; swapc = 1
      } else if op == "==" { opc = 4; swapc = 4 } else {
        opc = 5; swapc = 5
      };
      var expr = "";
      if left.ty == 1 {
        expr = string.format("nbx_cmp_ib({}, {}, {})",
                             [opc, left.c, __c_of(__box_value(right))])
      } else {
        expr = string.format("nbx_cmp_ib({}, {}, {})",
                             [swapc, right.c, __c_of(__box_value(left))])
      };
      return __atom_t(expr, string.format("{} {} {}",
                                          [__compare_ir(op), left.ir,
                                           right.ir]), 1)
    };
    return __lower_compare_vals(st, ctx, node, __box_value(left),
                                __box_value(right))
  };
  if node.k == ast.K_CAST {
    var target = node.type.name;
    let tpv = map.get(__lt_params, target);
    if tpv != null { let tps = tpv; target = tps };
    let x = __lower_typed(st, ctx, node.value);
    if target == "int" or target == "i64" {
      if x.ty == 1 { return x };
      if x.ty == 2 {
        return __atom_t(string.format("nbx_cast_fi({})", [x.c]),
                        string.format("cast int {}", [x.ir]), 1)
      };
      return __atom_t(string.format("nbx_to_int_i({})", [x.c]),
                      string.format("cast int {}", [x.ir]), 1)
    };
    if target == "i8" or target == "i16" or target == "i32" or target == "isize"
       or target == "u8" or target == "u16" or target == "u32"
       or target == "bool" or target == "char" {
      let iv = if x.ty == 1 { x.c }
               else if x.ty == 2 { string.format("nbx_cast_fi({})", [x.c]) }
               else { string.format("nbx_to_int_i({})", [x.c]) };
      return __atom_t(string.format("nbx_trunc_{}({})", [target, iv]),
                      string.format("cast {} {}", [target, x.ir]), 1)
    };
    if target == "u64" or target == "uint" or target == "usize" {
      let tn = if target == "uint" { "u64" } else { target };
      let iv = if x.ty == 1 { x.c }
               else if x.ty == 2 { string.format("nbx_cast_fi({})", [x.c]) }
               else { string.format("nbx_to_int_i({})", [x.c]) };
      return __atom(string.format("nb_uint64(nbx_trunc_{}({}))", [tn, iv]),
                    string.format("cast {} {}", [tn, x.ir]))
    };
    if target == "f32" {
      let fv = if x.ty == 2 { x.c }
               else if x.ty == 1 { string.format("nbx_cast_if({})", [x.c]) }
               else { string.format("nbx_to_float_d({})", [x.c]) };
      return __atom_t(string.format("nbx_trunc_f32({})", [fv]),
                      string.format("cast f32 {}", [x.ir]), 2)
    };
    if target == "float" or target == "f64" {
      if x.ty == 2 { return x };
      if x.ty == 1 {
        return __atom_t(string.format("nbx_cast_if({})", [x.c]),
                        string.format("cast float {}", [x.ir]), 2)
      };
      return __atom_t(string.format("nbx_to_float_d({})", [x.c]),
                      string.format("cast float {}", [x.ir]), 2)
    };
    let vb = __box_value(x);
    if target == "str" {
      return __atom(string.format("nbx_cast_tag({}, 1, \"str\")",
                                  [__c_of(vb)]),
                    string.format("cast str {}", [__ir_of(vb)]))
    };
    if target == "arr" {
      return __atom(string.format("nbx_cast_tag({}, 2, \"arr\")",
                                  [__c_of(vb)]),
                    string.format("cast arr {}", [__ir_of(vb)]))
    };
    if target == "record" {
      return __atom(string.format("nbx_cast_tag({}, 3, \"rec\")",
                                  [__c_of(vb)]),
                    string.format("cast rec {}", [__ir_of(vb)]))
    };
    if target == "handle" {
      return __atom(string.format("nbx_cast_tag({}, 6, \"handle\")",
                                  [__c_of(vb)]),
                    string.format("cast handle {}", [__ir_of(vb)]))
    };
    return vb
  };
  if node.k == ast.K_CALL {
    if array.len(node.args) == 1 {
      let sym = __direct_sym(st, ctx, node.callee);
      if sym == "nb_len" or sym == "nb_to_int" {
        let a = __lower_expr(st, ctx, array.at(node.args, 0));
        if sym == "nb_len" {
          return __atom_t(string.format("nbx_len_i({})", [__c_of(a)]),
                          string.format("dcall nb_len {}", [__ir_of(a)]), 1)
        };
        return __atom_t(string.format("nbx_to_int_i({})", [__c_of(a)]),
                        string.format("dcall nb_to_int {}", [__ir_of(a)]), 1)
      }
    };
    var rtarget = __direct_glue(st, ctx, node.callee);
    if rtarget == null {
      rtarget = __spec_target(st, ctx, node.callee, node.args, node.line, node.col);
      if rtarget == null {
        rtarget = __direct_fn(st, ctx, node.callee)
      }
    };
    if rtarget != null {
      let rret_v = map.get(__raw_ret, rtarget);
      let rsig_v = map.get(__raw_sigs, rtarget);
      if rret_v != null and rsig_v is not null {
        let rret<int> = rret_v;
        let rs = rsig_v;
        if rret > 0 and array.len(rs) == array.len(node.args) {
          let rc_args = vec.new();
          let rir_args = vec.new();
          var ri = 0;
          while ri < array.len(node.args) {
            let rv = __lower_typed(st, ctx, array.at(node.args, ri));
            let rt = array.at(rs, ri);
            if rt == 1 { vec.push(rc_args, __coerce_i(rv)) }
            else if rt == 2 { vec.push(rc_args, __coerce_f(rv)) }
            else { vec.push(rc_args, __box_c(rv)) };
            vec.push(rir_args, __ir_of(rv));
            ri = ri + 1
          };
          let rt_name = string.format("nbx_rt_{}", [vec.len(ctx.decls)]);
          if rret == 1 {
            vec.push(ctx.decls, string.format("int64_t {};", [rt_name]))
          } else {
            vec.push(ctx.decls, string.format("double {};", [rt_name]))
          };
          __emit(ctx,
                 string.format("{} = {}_raw({});",
                               [rt_name, rtarget,
                                string.join(vec.to_array(rc_args), ", ")]),
                 string.format("{} = rcall {} {}",
                               [rt_name, rtarget,
                                string.join(vec.to_array(rir_args), " ")]));
          return __atom_t(rt_name, rt_name, rret)
        }
      }
    }
  };
  __lower_expr_box(st, ctx, node)
};

let __lower_typed = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<record[kind:str, c:str, ir:str, ty:int]> {
  let v = __lower_typed_inner(st, ctx, node);
  if v.ty == 0 and map.has(st.auto_types, string.format("fc:{}:{}:{}:{}", [st.module_name, node.k, node.line, node.col])) == 1 {
    return __emit_temp(ctx,
                       string.format("nb_field({}, \"__call\", 6)", [__c_of(v)]),
                       string.format("field {} \"__call\"", [__ir_of(v)]))
  };
  v
};

let __lower_expr = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<record[kind:str, c:str, ir:str, ty:int]> {
  __box_value(__lower_typed(st, ctx, node))
};

;; 分配一个临时变量并写 `t = <expr>;`（stage0 emit_temp）。
let __emit_temp = lmb (let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>, let c_expr<str>, let ir_expr<str>)<record[kind:str, c:str, ir:str, ty:int]> {
  let temp = __new_temp(ctx);
  __emit(ctx, string.format("{} = {};", [temp, c_expr]),
         string.format("{} = {}", [temp, ir_expr]));
  __temp_value(temp)
};

;; 比较（stage0 lower_compare）。`not in` / `is not` 是两个节点：先算内层
;; 谓词到临时变量，再套 nb_not——临时变量编号因此比"直接取反"多一个。
let __lower_compare_vals = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, op:str, l:Node, r:Node]>,  let left<record[kind:str, c:str, ir:str, ty:int]>, 
                                 let right<record[kind:str, c:str, ir:str, ty:int]>)<record[kind:str, c:str, ir:str, ty:int]> {
  if node.op == "not in" {
    let inner = __emit_temp(ctx,
                            string.format("nb_in({}, {})",
                                          [__c_of(left), __c_of(right)]),
                            string.format("in {} {}",
                                          [__ir_of(left), __ir_of(right)]));
    return __emit_temp(ctx, string.format("nb_not({})", [__c_of(inner)]),
                       string.format("not {}", [__ir_of(inner)]))
  };
  if node.op == "is not" {
    let inner = __emit_temp(ctx,
                            string.format("nb_is({}, {})",
                                          [__c_of(left), __c_of(right)]),
                            string.format("is {} {}",
                                          [__ir_of(left), __ir_of(right)]));
    return __emit_temp(ctx, string.format("nb_not({})", [__c_of(inner)]),
                       string.format("not {}", [__ir_of(inner)]))
  };
  __emit_temp(ctx,
              string.format("{}({}, {})",
                            [__compare_c(node.op), __c_of(left),
                             __c_of(right)]),
              string.format("{} {} {}",
                            [__compare_ir(node.op), __ir_of(left),
                             __ir_of(right)]))
};

let __lower_compare = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, op:str, l:Node, r:Node]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let left = __lower_expr(st, ctx, node.l);
  let right = __lower_expr(st, ctx, node.r);
  __lower_compare_vals(st, ctx, node, left, right)
};

;; 短路逻辑（stage0 lower_logical）。形状见 09 §5.5：
;;   and: result = left; if (!truth) goto end; <right>; result = right;
;;        result = nb_int(truth(result)); end:;
;;   or : result = left; if (!truth) goto false_label; result = int 1;
;;        goto end; false_label:; <right>; result = right; result = norm; end:;
;; 右侧必须 capture：它的语句不能出现在"跳转之后才该执行"的位置之前。
;; 注意 result/end 的取号在右侧降级**之后**（stage0 就是这样，别提前）。
let __lower_logical = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, op:str, l:Node, r:Node]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let left = __lower_expr(st, ctx, node.l);
  let right_cap = __capture(ctx);
  let right = __lower_expr(st, ctx, node.r);
  __capture_end(ctx, right_cap);
  let result = __new_temp(ctx);
  let end = __new_label(ctx);
  __emit(ctx, string.format("{} = {};", [result, __c_of(left)]),
         string.format("{} = {}", [result, __ir_of(left)]));
  if node.op == "and" {
    __emit(ctx,
           string.format("if (!nb_truth({})) goto {};", [result, end]),
           string.format("br_false {} {}", [result, end]));
    __replay(ctx, right_cap);
    __emit(ctx, string.format("{} = {};", [result, __c_of(right)]),
           string.format("{} = {}", [result, __ir_of(right)]));
    __emit(ctx, string.format("{} = nb_int(nb_truth({}));", [result, result]),
           string.format("{} = norm {}", [result, result]));
    __emit(ctx, string.format("{}:;", [end]), string.format("{}:", [end]))
  } else {
    let false_label = __new_label(ctx);
    __emit(ctx,
           string.format("if (!nb_truth({})) goto {};", [result, false_label]),
           string.format("br_false {} {}", [result, false_label]));
    __emit(ctx, string.format("{} = nb_int(1);", [result]),
           string.format("{} = int 1", [result]));
    __emit(ctx, string.format("goto {};", [end]),
           string.format("goto {}", [end]));
    __emit(ctx, string.format("{}:;", [false_label]),
           string.format("{}:", [false_label]));
    __replay(ctx, right_cap);
    __emit(ctx, string.format("{} = {};", [result, __c_of(right)]),
           string.format("{} = {}", [result, __ir_of(right)]));
    __emit(ctx, string.format("{} = nb_int(nb_truth({}));", [result, result]),
           string.format("{} = norm {}", [result, result]));
    __emit(ctx, string.format("{}:;", [end]), string.format("{}:", [end]))
  };
  __temp_value(result)
};

;; 调用（stage0 lower_call / 09 §5.11）：
;;   callee 先降级，再从左到右降级实参；每次调用一个新实参数组 a<n>。
;;   无实参时 C 传 NULL 而不是 a<n>（09 §5.11 的模板）。
;; 直接绑定的 c_bind_func：
;;   * `let f = c_bind_func("nb_x", …); f(a, b)`：本地直接绑定；
;;   * `mod.go(a, b)`：mod 的 export go 是直接绑定（v3.48，跨模块）。
;; 两种情况闭包目标都是编译期已知的静态 glue，且 `let` 不会被改写，所以调用点
;; 直接调 glue，省掉"读槽位/模块字段 → 取闭包 → 间接跳转"。
;; `var` 绑定、非导出/非直接绑定、被局部变量遮蔽的 mod 名仍走 nb_call。
let __direct_glue = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let callee<Node>)<str?> {
  if callee.k == ast.K_SYM {
    let found = __lookup(ctx, callee.name);
    if found.found == 0 { return null };
    return found.entry.direct
  };
  if callee.k == ast.K_FIELD {
    let slot = __module_of(st, ctx, callee.recv);
    if slot.found == 1 {
      let table = map.get(st.export_direct, slot.module);
      if table is not null {
        return map.get(table, callee.name)
      }
    }
  };
  null
};

;; v3.55：静态函数调用。模块顶层 `let f = lmb ...` 的闭包环境只可能是
;; 模块初始化作用域；v3.52 之后模块顶层绑定全部是文件级 C 全局，函数体
;; 不读 env 的模块槽位，因此直调可传 NULL env（与 c_bind glue 相同）。
;; 只记录模块顶层 let 直绑 lmb：局部 lmb 可能捕获外层局部变量、var 可能
;; 被改写，均退回 nb_call。
let __direct_sym = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let callee<Node>)<str?> {
  if callee.k == ast.K_SYM {
    let found = __lookup(ctx, callee.name);
    if found.found == 0 { return null };
    return found.entry.cb_sym
  };
  if callee.k == ast.K_FIELD {
    let slot = __module_of(st, ctx, callee.recv);
    if slot.found == 1 {
      let table = map.get(st.export_sym, slot.module);
      if table is not null {
        return map.get(table, callee.name)
      }
    }
  };
  null
};

let __direct_fn = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let callee<Node>)<str?> {
  if callee.k == ast.K_SYM {
    let found = __lookup(ctx, callee.name);
    if found.found == 0 { return null };
    if found.entry.fn_id >= 0 {
      return string.format("fn_{}", [found.entry.fn_id])
    };
    if found.entry.fn_ref != null {
      return found.entry.fn_ref
    };
    return null
  };
  if callee.k == ast.K_FIELD {
    let slot = __module_of(st, ctx, callee.recv);
    if slot.found == 1 {
      let table = map.get(st.export_fn, slot.module);
      if table is not null {
        return map.get(table, callee.name)
      }
    }
  };
  null
};

let __static_type_name = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<str> {
  if node.k == ast.K_INT { return "int" };
  if node.k == ast.K_FLOAT { return "float" };
  if node.k == ast.K_STR { return "str" };
  if node.k == ast.K_CAST { return __type_name_of(node.type) };
  if node.k == ast.K_SYM {
    let found = __lookup(ctx, node.name);
    if found.found == 0 { return "" };
    if found.entry.unbox == 1 { return "int" };
    if found.entry.unbox == 2 { return "float" };
    return ""
  };
  if node.k == ast.K_UNARY and node.op == "-" {
    return __static_type_name(st, ctx, node.x)
  };
  if node.k == ast.K_BINARY {
    let op = node.op;
    if op != "+" and op != "-" and op != "*" and op != "/" { return "" };
    let lt = __static_type_name(st, ctx, node.l);
    let rt = __static_type_name(st, ctx, node.r);
    if lt == "" or rt == "" { return "" };
    if lt == "float" or rt == "float" { return "float" };
    return "int"
  };
  ""
};

let __spec_pick = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let specs<map<str,str>>,  let args<arr<Node>>,  let rows<arr<arr<str>>?>)<str?> {
  if rows is not null {
    let rrows = rows;
    let rparts<vec<str>> = vec.new();
    var ri = 0;
    while ri < array.len(rrows) {
      let row = array.at(rrows, ri);
      if array.len(row) == 0 { return null };
      let rname = __lt_subst(array.at(row, 0));
      vec.push(rparts, rname);
      ri = ri + 1
    };
    let rkey = string.join(vec.to_array(rparts), ",");
    return map.get(specs, rkey)
  };
  let parts<vec<str>> = vec.new();
  var i<int> = 0;
  while i < array.len(args) {
    let t = __static_type_name(st, ctx, array.at(args, i));
    if t == "" { return null };
    vec.push(parts, t);
    i = i + 1
  };
  let key = string.join(vec.to_array(parts), ",");
  map.get(specs, key)
};

let __spec_target = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let callee<Node>,  let args<arr<Node>>,  let line<int>,  let col<int>)<str?> {
  let trows = map.get(st.auto_types, string.format("t:{}:{}:{}", [st.module_name, line, col]));
  let crows = map.get(st.auto_types, string.format("c:{}:{}:{}", [st.module_name, line, col]));
  var rows = trows;
  if rows is null { rows = crows };
  if callee.k == ast.K_SYM {
    let found = __lookup(ctx, callee.name);
    if found.found == 0 { return null };
    let specs = found.entry.fn_specs;
    if map.len(specs) == 0 { return null };
    return __spec_pick(st, ctx, specs, args, rows)
  };
  if callee.k == ast.K_FIELD {
    let slot = __module_of(st, ctx, callee.recv);
    if slot.found == 1 {
      let table = map.get(st.export_specs, slot.module);
      if table is not null {
        let specs = map.get(table, callee.name);
        if specs is not null {
          return __spec_pick(st, ctx, specs, args, rows)
        }
      }
    }
  };
  null
};

let __option_call = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<str> {
  if node.k != ast.K_CALL { return "" };
  let callee = node.callee;
  if callee.k != ast.K_FIELD { return "" };
  let slot = __module_of(st, ctx, callee.recv);
  if slot.found == 1 and slot.module == "std/core/option" {
    return callee.name
  };
  ""
};

let __result_call = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<str> {
  if node.k != ast.K_CALL { return "" };
  let callee = node.callee;
  if callee.k != ast.K_FIELD { return "" };
  let slot = __module_of(st, ctx, callee.recv);
  if slot.found == 1 and slot.module == "std/core/result" {
    return callee.name
  };
  ""
};

let __lower_call = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, callee:Node, args:arr<Node>, type_args:arr<NodeType>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let td_rows = map.get(st.auto_types, string.format("td:{}:{}:{}", [st.module_name, node.line, node.col]));
  if td_rows is not null and array.len(td_rows) > 0 {
    let row = array.at(td_rows, 0);
    let tr_name = array.at(row, 0);
    let concrete_t = __lt_subst(array.at(row, 1));
    let mname = array.at(row, 2);
    let mode = array.at(row, 3);
    let ikey = string.format("{}:{}:{}", [tr_name, concrete_t, mname]);
    var fn_t = map.get(__impl_fns, ikey);
    if fn_t == null and array.len(row) >= 5 {
      let gkey_suf = array.at(row, 4);
      let gkey = string.format("{}:{}:{}", [tr_name, gkey_suf, mname]);
      let gdef_opt = map.get(__gen_impl_defs, gkey);
      if gdef_opt is not null {
        let gdef = gdef_opt;
        let new_lt<map<str,str>> = map.new();
        __gen_impl_bind(gdef.target, concrete_t, gdef.t_params, new_lt);
        let prev_lt = __lt_params;
        __lt_params = new_lt;
        let made = __lower_lambda_one(st, ctx, gdef.mv, [], 0);
        __lt_params = prev_lt;
        let spec_fn = string.format("fn_{}", [made.id]);
        map.put(__impl_fns, ikey, spec_fn);
        fn_t = spec_fn
      }
    };
    if fn_t != null {
      let fn_target<str> = fn_t;
      let all_nodes<vec<Node>> = vec.new();
      if mode == "dot" {
        let cal_f = node.callee;
        if cal_f.k == ast.K_FIELD { vec.push(all_nodes, cal_f.recv) }
      };
      var ai0 = 0;
      while ai0 < array.len(node.args) {
        vec.push(all_nodes, array.at(node.args, ai0));
        ai0 = ai0 + 1
      };
      let n_all = vec.len(all_nodes);
      let rsig = map.get(__raw_sigs, fn_target);
      if rsig is not null and array.len(rsig) == n_all {
        let rc_args = vec.new();
        let rir_args = vec.new();
        var ri = 0;
        while ri < n_all {
          let rv = __lower_typed(st, ctx, vec.get(all_nodes, ri));
          let rt = array.at(rsig, ri);
          if rt == 1 { vec.push(rc_args, __coerce_i(rv)) }
          else if rt == 2 { vec.push(rc_args, __coerce_f(rv)) }
          else { vec.push(rc_args, __box_c(rv)) };
          vec.push(rir_args, __ir_of(rv));
          ri = ri + 1
        };
        let result = __new_temp(ctx);
        var rret<int> = 0;
        let rret_v = map.get(__raw_ret, fn_target);
        if rret_v != null { let rv2<int> = rret_v; rret = rv2 };
        let call_c = string.format("{}_raw({})", [fn_target, string.join(vec.to_array(rc_args), ", ")]);
        if rret == 1 {
          __emit(ctx, string.format("{} = nb_int({});", [result, call_c]),
                 string.format("{} = tcall {}", [result, fn_target]))
        } else if rret == 2 {
          __emit(ctx, string.format("{} = nb_float({});", [result, call_c]),
                 string.format("{} = tcall {}", [result, fn_target]))
        } else {
          __emit(ctx, string.format("{} = {};", [result, call_c]),
                 string.format("{} = tcall {}", [result, fn_target]))
        };
        return __temp_value(result)
      };
      let slot = __new_argv_slot(ctx, n_all);
      var bi = 0;
      while bi < n_all {
        let bv = __lower_expr(st, ctx, vec.get(all_nodes, bi));
        __emit(ctx, string.format("{}[{}] = {};", [slot, bi, __c_of(bv)]),
               string.format("{}[{}] = {}", [slot, bi, __ir_of(bv)]));
        bi = bi + 1
      };
      let result = __new_temp(ctx);
      __emit(ctx, string.format("{} = {}(NULL, {}, {});", [result, fn_target, slot, n_all]),
             string.format("{} = tcall {} {}", [result, fn_target, n_all]));
      return __temp_value(result)
    }
  };
  let opt_op = __option_call(st, ctx, node);
  if (opt_op == "is_some" or opt_op == "is_none") and array.len(node.args) == 1 {
    let ov = __lower_expr(st, ctx, array.at(node.args, 0));
    let result = __new_temp(ctx);
    if opt_op == "is_some" {
      __emit(ctx,
             string.format("{} = nb_field({}, \"has\", 3);",
                           [result, __c_of(ov)]),
             string.format("{} = opt_is_some {}", [result, __ir_of(ov)]))
    } else {
      __emit(ctx,
             string.format("{} = nb_int(1 - nbx_unbox_i(nb_field({}, \"has\", 3)));",
                           [result, __c_of(ov)]),
             string.format("{} = opt_is_none {}", [result, __ir_of(ov)]))
    };
    return __temp_value(result)
  };
  let res_op = __result_call(st, ctx, node);
  if (res_op == "is_ok" or res_op == "is_err") and array.len(node.args) == 1 {
    let rv = __lower_expr(st, ctx, array.at(node.args, 0));
    let result = __new_temp(ctx);
    if res_op == "is_ok" {
      __emit(ctx,
             string.format("{} = nb_int(nbx_unbox_i(nb_field({}, \"k\", 1)) == 0 ? 1LL : 0LL);",
                           [result, __c_of(rv)]),
             string.format("{} = res_is_ok {}", [result, __ir_of(rv)]))
    } else {
      __emit(ctx,
             string.format("{} = nb_int(nbx_unbox_i(nb_field({}, \"k\", 1)) == 1 ? 1LL : 0LL);",
                           [result, __c_of(rv)]),
             string.format("{} = res_is_err {}", [result, __ir_of(rv)]))
    };
    return __temp_value(result)
  };
  var target = __direct_glue(st, ctx, node.callee);
  if target == null {
    target = __spec_target(st, ctx, node.callee, node.args, node.line, node.col);
    if target == null {
      target = __direct_fn(st, ctx, node.callee)
    }
  };
  var callee<record[kind:str, c:str, ir:str, ty:int]> = __zero_atom;
  if target == null {
    callee = __lower_expr(st, ctx, node.callee)
  };
  let argc = array.len(node.args);
  let sym = __direct_sym(st, ctx, node.callee);
  let args = vec.new();
  var pre = 0;
  if target != null and sym == "nb_at" and argc == 2 {
    let recv = __lower_expr(st, ctx, array.at(node.args, 0));
    let iv = __lower_typed(st, ctx, array.at(node.args, 1));
    if iv.ty == 1 {
      let result = __new_temp(ctx);
      __emit(ctx,
             string.format("{} = nbx_at_i({}, {});",
                           [result, __c_of(recv), iv.c]),
             string.format("{} = at {} {}", [result, __ir_of(recv), iv.ir]));
      return __temp_value(result)
    };
    vec.push(args, recv);
    vec.push(args, __box_value(iv));
    pre = 1
  };
  if target != null and sym == "nb_set_at" and argc == 3 {
    let recv = __lower_expr(st, ctx, array.at(node.args, 0));
    let iv = __lower_typed(st, ctx, array.at(node.args, 1));
    let vv = __lower_typed(st, ctx, array.at(node.args, 2));
    let vb = __box_value(vv);
    if iv.ty == 1 {
      let result = __new_temp(ctx);
      __emit(ctx,
             string.format("{} = nbx_set_at_i({}, {}, {});",
                           [result, __c_of(recv), iv.c, __c_of(vb)]),
             string.format("{} = set_at {} {} {}",
                           [result, __ir_of(recv), iv.ir, __ir_of(vb)]));
      return __temp_value(result)
    };
    vec.push(args, recv);
    vec.push(args, __box_value(iv));
    vec.push(args, vb);
    pre = 1
  };
  if pre == 0 and target != null and sym == "nb_format_values" and argc == 2 {
    let fmt_arg = array.at(node.args, 0);
    let arr_arg = array.at(node.args, 1);
    if arr_arg.k == ast.K_ARRAY {
      let elems = arr_arg.elements;
      let en = array.len(elems);
      if en > 0 and en <= 16 {
        let fv = __lower_expr(st, ctx, fmt_arg);
        let evs = vec.new();
        var ei = 0;
        while ei < en {
          vec.push(evs, __lower_expr(st, ctx, array.at(elems, ei)));
          ei = ei + 1
        };
        let slot = __new_argv_slot(ctx, en);
        let aname = string.format("{}_arr", [slot]);
        vec.push(ctx.decls, string.format("NbArr {};", [aname]));
        ei = 0;
        while ei < en {
          let ev = vec.get(evs, ei);
          __emit(ctx,
                 string.format("{}[{}] = {};", [slot, ei, __c_of(ev)]),
                 string.format("stack_arr_put {} {} {}", [slot, ei, __ir_of(ev)]));
          ei = ei + 1
        };
        __emit(ctx,
               string.format("{}.len = {}; {}.items = {};",
                             [aname, en, aname, slot]),
               string.format("stack_arr_new {} {}", [aname, en]));
        vec.push(args, fv);
        vec.push(args,
                 __atom(string.format("(NbVal){{NB_TAG_ARR, {{.p = &{}}}}}",
                                      [aname]),
                        aname));
        pre = 1
      }
    }
  };
  if pre == 0 and target != null and sym == "nb_join" and argc == 2 {
    let arr_arg = array.at(node.args, 0);
    let sep_arg = array.at(node.args, 1);
    if arr_arg.k == ast.K_ARRAY {
      let elems = arr_arg.elements;
      let en = array.len(elems);
      if en > 0 and en <= 16 {
        let evs = vec.new();
        var ei = 0;
        while ei < en {
          vec.push(evs, __lower_expr(st, ctx, array.at(elems, ei)));
          ei = ei + 1
        };
        let sv = __lower_expr(st, ctx, sep_arg);
        let slot = __new_argv_slot(ctx, en);
        let aname = string.format("{}_arr", [slot]);
        vec.push(ctx.decls, string.format("NbArr {};", [aname]));
        ei = 0;
        while ei < en {
          let ev = vec.get(evs, ei);
          __emit(ctx,
                 string.format("{}[{}] = {};", [slot, ei, __c_of(ev)]),
                 string.format("stack_arr_put {} {} {}", [slot, ei, __ir_of(ev)]));
          ei = ei + 1
        };
        __emit(ctx,
               string.format("{}.len = {}; {}.items = {};",
                             [aname, en, aname, slot]),
               string.format("stack_arr_new {} {}", [aname, en]));
        vec.push(args,
                 __atom(string.format("(NbVal){{NB_TAG_ARR, {{.p = &{}}}}}",
                                      [aname]),
                        aname));
        vec.push(args, sv);
        pre = 1
      }
    }
  };
  var i = 0;
  if pre == 0 and target != null {
    let rsig = map.get(__raw_sigs, target);
    if rsig is not null {
      let rs = rsig;
      if array.len(rs) == argc {
        let rc_args = vec.new();
        let rir_args = vec.new();
        var ri = 0;
        while ri < argc {
          let rv = __lower_typed(st, ctx, array.at(node.args, ri));
          let rt = array.at(rs, ri);
          if rt == 1 {
            vec.push(rc_args, __coerce_i(rv))
          } else if rt == 2 {
            vec.push(rc_args, __coerce_f(rv))
          } else {
            vec.push(rc_args, __box_c(rv))
          };
          vec.push(rir_args, __ir_of(rv));
          ri = ri + 1
        };
        let result = __new_temp(ctx);
        var rret<int> = 0;
        let rret_v = map.get(__raw_ret, target);
        if rret_v != null { let rv2<int> = rret_v; rret = rv2 };
        let call_c = string.format("{}_raw({})",
                                   [target, string.join(vec.to_array(rc_args), ", ")]);
        if rret == 1 {
          __emit(ctx, string.format("{} = nb_int({});", [result, call_c]),
                 string.format("{} = rcall {} {}",
                               [result, target,
                                string.join(vec.to_array(rir_args), " ")]))
        } else if rret == 2 {
          __emit(ctx, string.format("{} = nb_float({});", [result, call_c]),
                 string.format("{} = rcall {} {}",
                               [result, target,
                                string.join(vec.to_array(rir_args), " ")]))
        } else {
          __emit(ctx, string.format("{} = {};", [result, call_c]),
                 string.format("{} = rcall {} {}",
                               [result, target,
                                string.join(vec.to_array(rir_args), " ")]))
        };
        return __temp_value(result)
      }
    }
  };
  if pre == 0 {
    while i < argc {
      vec.push(args, __lower_expr(st, ctx, array.at(node.args, i)));
      i = i + 1
    }
  };
  let result = __new_temp(ctx);
  if target != null and sym != null
     and __builtin_arity(sym, argc) == 1 {
    if sym == "nb_set_at" {
      __emit(ctx,
             string.format("nb_set_at({}, {}, {}); {} = nb_null();",
                           [__c_of(vec.get(args, 0)),
                            __c_of(vec.get(args, 1)),
                            __c_of(vec.get(args, 2)), result]),
             string.format("{} = set_at {} {} {}",
                           [result, __ir_of(vec.get(args, 0)),
                            __ir_of(vec.get(args, 1)),
                            __ir_of(vec.get(args, 2))]))
    } else if argc == 0 {
      __emit(ctx, string.format("{} = {}();", [result, sym]),
             string.format("{} = dcall {} NULL 0", [result, sym]))
    } else {
      var call_args = "";
      var call_ir = "";
      if argc == 1 {
        call_args = __c_of(vec.get(args, 0));
        call_ir = __ir_of(vec.get(args, 0))
      } else if argc == 2 {
        call_args = string.format("{}, {}", [__c_of(vec.get(args, 0)),
                                              __c_of(vec.get(args, 1))]);
        call_ir = string.format("{} {}", [__ir_of(vec.get(args, 0)),
                                         __ir_of(vec.get(args, 1))])
      } else {
        call_args = string.format("{}, {}, {}", [__c_of(vec.get(args, 0)),
                                                 __c_of(vec.get(args, 1)),
                                                 __c_of(vec.get(args, 2))]);
        call_ir = string.format("{} {} {}", [__ir_of(vec.get(args, 0)),
                                           __ir_of(vec.get(args, 1)),
                                           __ir_of(vec.get(args, 2))])
      };
      __emit(ctx, string.format("{} = {}({});", [result, sym, call_args]),
             string.format("{} = dcall {} {}", [result, sym, call_ir]))
    };
    return __temp_value(result)
  };
  if array.len(node.args) > 0 {
    let array_name = __new_argv_slot(ctx, array.len(node.args));
    i = 0;
    while i < array.len(node.args) {
      let value = vec.get(args, i);
      __emit(ctx,
             string.format("{}[{}] = {};",
                           [array_name, i, __c_of(value)]),
             string.format("{}[{}] = {}",
                           [array_name, i, __ir_of(value)]));
      i = i + 1
    };
    if target != null {
      __emit(ctx,
             string.format("{} = {}(NULL, {}, {});",
                           [result, target, array_name, array.len(node.args)]),
             string.format("{} = dcall {} {} {}",
                           [result, target, array_name, array.len(node.args)]))
    } else {
      __emit(ctx,
             string.format("{} = nb_call({}, {}, {});",
                           [result, __c_of(callee), array_name,
                            array.len(node.args)]),
             string.format("{} = call {} {} {}",
                           [result, __ir_of(callee), array_name,
                            array.len(node.args)]))
    }
  } else {
    if target != null {
      __emit(ctx,
             string.format("{} = {}(NULL, NULL, 0);", [result, target]),
             string.format("{} = dcall {} NULL 0", [result, target]))
    } else {
      __emit(ctx,
             string.format("{} = nb_call({}, NULL, 0);",
                           [result, __c_of(callee)]),
             string.format("{} = call {} NULL 0",
                           [result, __ir_of(callee)]))
    }
  };
  __temp_value(result)
};

;; ═══════════════════════════════════════════════════════════════════════
;; 复杂表达式：块 / if / while / for / match / lmb / record / array
;; （stage0 lower_block … lower_array）
;; ═══════════════════════════════════════════════════════════════════════

;; 块尾判断：最后一条是**不带分号**的 ExprStmt 时，它的值就是块的值；否则
;; 块值是 null（00 §4）。stage0 的 body_prefix / block_tail 就按这一条分。
let __is_block_tail = lmb (let block<record[k:int, line:int, col:int, body:arr<Node>]>)<int> {
  let body = block.body;
  if array.len(body) == 0 { return 0 };
  let last = array.at(body, array.len(body) - 1);
  if last.k != ast.K_EXPR_STMT { return 0 };
  if last.semi == 1 { return 0 };
  1
};

;; 除尾表达式之外的语句条数（stage0 body_prefix 的切片长度）。
let __prefix_len = lmb (let block<record[k:int, line:int, col:int, body:arr<Node>]>)<int> {
  if __is_block_tail(block) == 1 {
    return array.len(block.body) - 1
  };
  array.len(block.body)
};

;; 块尾表达式的降级（stage0 block_tail）。没有尾表达式时给原子 null。
;; 注意：有尾表达式时**先写这里的位置**再降级表达式——stage0 在 block_tail
;; 里重设 self.here 并 emit_here，这是快照里尾表达式那行 here 的来源。
let __block_tail = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let block<record[k:int, line:int, col:int, body:arr<Node>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  if __is_block_tail(block) == 0 {
    return __atom("nb_null()", "null")
  };
  let stmt = array.at(block.body, array.len(block.body) - 1);
  st.here_line = stmt.line;
  st.here_col = stmt.col;
  __emit_here(st, ctx);
  if stmt.k == ast.K_EXPR_STMT {
    return __lower_expr(st, ctx, stmt.expr)
  };
  __atom("nb_null()", "null")
};

;; 块表达式（stage0 lower_block / 09 §5.2）：
;;   NScope *saveN = cur;
;;   cur = nb_scope_new(saveN, 本块槽位数);
;;   <slot_def 全部>
;;   <语句...>
;;   t = <尾表达式>;
;;   cur = saveN;
;; 结果必须在恢复 cur 之前写进 t：尾表达式可能是 nb_slot_get(cur, …)。
let __lower_block = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, body:arr<Node>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let frame = __frame_new();
  if ctx.localize == 1 {
    frame.local_prefix = string.format("nbx_lb_{}", [ctx.local_blocks]);
    ctx.local_blocks = ctx.local_blocks + 1
  };
  let body = node.body;
  var i = 0;
  while i < array.len(body) {
    let stmt = array.at(body, i);
    if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
      __declare(st, frame, stmt.name, stmt.k == ast.K_LET, stmt.value)
    };
    i = i + 1
  };
  ;; 09 §2（v3.36）：没有绑定的块不建作用域，也不压 frame —— depth 直接从
  ;; 运行期真实的链上数，少一层就自动少一层，不需要重映射。
  if frame.count == 0 {
    let prefix = __prefix_len(node);
    i = 0;
    while i < prefix {
      __lower_stmt(st, ctx, array.at(body, i));
      i = i + 1
    };
    let value0 = __block_tail(st, ctx, node);
    let result0 = __new_temp(ctx);
    __emit(ctx, string.format("{} = {};", [result0, __c_of(value0)]),
           string.format("{} = {}", [result0, __ir_of(value0)]));
    return __temp_value(result0)
  };
  if ctx.localize == 1 {
    i = 0;
    while i < array.len(body) {
      let stmt = array.at(body, i);
      if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
        var un = __ann_scalar_ty(stmt.types);
        if un == 0 {
          un = __simple_expr_ty(st, ctx, frame, stmt.value)
        };
        if un > 0 {
          let en = map.get(frame.table, stmt.name);
          if en is not null { en.unbox = un }
        }
      };
      i = i + 1
    };
    i = 0;
    while i < array.len(body) {
      let stmt = array.at(body, i);
      if stmt.k == ast.K_LET {
        let lv = stmt.value;
        if lv.k == ast.K_RECORD {
          if __name_escapes(node, stmt.name) == 0 {
            let en = map.get(frame.table, stmt.name);
            if en is not null and en.local != null {
              let names = vec.new();
              var fi = 0;
              while fi < array.len(lv.fields) {
                vec.push(names, array.at(lv.fields, fi).name);
                fi = fi + 1
              };
              en.stack_rec = 1;
              en.stack_n = array.len(lv.fields);
              en.stack_shape = __shape(ctx, vec.to_array(names), 0)
            }
          }
        } else if lv.k == ast.K_CALL {
          let opt_op = __option_call(st, ctx, lv);
          if (opt_op == "some" and array.len(lv.args) == 1)
             or (opt_op == "none" and array.len(lv.args) == 0) {
            if __name_escapes(node, stmt.name) == 0 {
              let en = map.get(frame.table, stmt.name);
              if en is not null and en.local != null {
                if opt_op == "some" {
                  en.stack_rec = 2;
                  en.stack_n = 2;
                  en.stack_shape = __shape(ctx, ["has", "value"], 0)
                } else {
                  en.stack_rec = 3;
                  en.stack_n = 1;
                  en.stack_shape = __shape(ctx, ["has"], 0)
                }
              }
            }
          } else {
            let res_op = __result_call(st, ctx, lv);
            if (res_op == "ok" or res_op == "err") and array.len(lv.args) == 1 {
              if __name_escapes(node, stmt.name) == 0 {
                let en = map.get(frame.table, stmt.name);
                if en is not null and en.local != null {
                  if res_op == "ok" {
                    en.stack_rec = 4;
                    en.stack_n = 2;
                    en.stack_shape = __shape(ctx, ["k", "value"], 0)
                  } else {
                    en.stack_rec = 5;
                    en.stack_n = 2;
                    en.stack_shape = __shape(ctx, ["k", "error"], 0)
                  }
                }
              }
            }
          }
        }
      };
      i = i + 1
    };
    let n_le = vec.len(frame.entries);
    var li = 0;
    while li < n_le {
      let le = vec.get(frame.entries, li);
      if le.local != null {
        if le.stack_rec >= 1 {
          vec.push(ctx.decls,
                   string.format("NbRec {}_r;", [le.local]));
          if le.stack_n > 0 {
            vec.push(ctx.decls,
                     string.format("NbVal {}_v[{}];",
                                   [le.local, le.stack_n]))
          }
        };
        if le.unbox == 1 {
          vec.push(ctx.decls,
                   string.format("int64_t {} = 0;", [le.local]))
        } else if le.unbox == 2 {
          vec.push(ctx.decls,
                   string.format("double {} = 0.0;", [le.local]))
        } else {
          vec.push(ctx.decls,
                   string.format("NbVal {} = {{NB_TAG_UNINIT, {{0}}}};",
                                 [le.local]))
        }
      };
      li = li + 1
    }
  };
  let save = __new_save(ctx);
  let lambdas_before = st.lambdas;
  vec.push(ctx.scopes, frame);
  vec.push(ctx.saves_active, save);
  let result = __new_temp(ctx);
  let body_cap = __capture(ctx);
  let prefix = __prefix_len(node);
  i = 0;
  while i < prefix {
    __lower_stmt(st, ctx, array.at(body, i));
    i = i + 1
  };
  let value = __block_tail(st, ctx, node);
  __emit(ctx, string.format("{} = {};", [result, __c_of(value)]),
         string.format("{} = {}", [result, __ir_of(value)]));
  __capture_end(ctx, body_cap);
  vec.pop(ctx.saves_active);
  vec.pop(ctx.scopes);
  ;; 块体里出现过 lmb → 可能被闭包捕获 → 只能放 arena。
  var enter<record[c:str, ir:str]> = __zero_scope;
  if ctx.localize == 1 {
    enter = __local_scope(ctx, save)
  } else {
    var escape = 0;
    if st.lambdas != lambdas_before { escape = 1 };
    enter = __scope_enter(ctx, frame, save, escape)
  };
  __emit(ctx, string.format("NScope *{} = cur;", [save]),
         string.format("{} = cur", [save]));
  __emit(ctx, string.format("cur = {};", [enter.c]), enter.ir);
  if ctx.localize == 1 {
    let n_le = vec.len(frame.entries);
    var li = 0;
    while li < n_le {
      let le = vec.get(frame.entries, li);
      if le.local != null and le.unbox == 0 {
        __emit(ctx,
               string.format("{}.tag = NB_TAG_UNINIT;", [le.local]),
               string.format("local_reset {}", [le.local]))
      };
      li = li + 1
    }
  };
  __replay(ctx, body_cap);
  __emit(ctx, string.format("cur = {};", [save]),
         string.format("cur = {}", [save]));
  __temp_value(result)
};

;; if 表达式（stage0 lower_if / 09 §5.6）。then/else 两支都先 capture，
;; 等骨架（条件跳转、两个标签）写完再依次插回。
;; 无 else 时：`t = nb_null();` 直接填在 else 位置（09 §5.6 的模板）。
;; 取号顺序：cond → then/else 内部 → result → l_else → l_end（照抄 stage0）。
let __lower_if = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, cond:Node, then:record[k:int, line:int, col:int, body:arr<Node>], els:Node?]>)<record[kind:str, c:str, ir:str, ty:int]> {
  var cond = __lower_typed(st, ctx, node.cond);
  if cond.ty == 2 { cond = __box_value(cond) };
  let then_cap = __capture(ctx);
  let then_value = __lower_expr(st, ctx, node.then);
  __capture_end(ctx, then_cap);
  var else_cap<record[lines:vec<str>, ir:vec<str>, old_lines:vec<str>, old_ir:vec<str>]> = __zero_cap;
  var else_value<record[kind:str, c:str, ir:str, ty:int]> = __zero_atom;
  var has_else<int> = 0;
  if node.els is not null {
    else_cap = __capture(ctx);
    else_value = __lower_expr(st, ctx, node.els);
    __capture_end(ctx, else_cap);
    has_else = 1
  };
  let result = __new_temp(ctx);
  let l_else = __new_label(ctx);
  let l_end = __new_label(ctx);
  var cond_test = string.format("!nb_truth({})", [__c_of(cond)]);
  if cond.ty == 1 { cond_test = string.format("!({})", [cond.c]) };
  __emit(ctx,
         string.format("if ({}) goto {};", [cond_test, l_else]),
         string.format("br_false {} {}", [__ir_of(cond), l_else]));
  __replay(ctx, then_cap);
  __emit(ctx, string.format("{} = {};", [result, __c_of(then_value)]),
         string.format("{} = {}", [result, __ir_of(then_value)]));
  __emit(ctx, string.format("goto {};", [l_end]),
         string.format("goto {}", [l_end]));
  __emit(ctx, string.format("{}:;", [l_else]),
         string.format("{}:", [l_else]));
  if has_else == 0 {
    __emit(ctx, string.format("{} = nb_null();", [result]),
           string.format("{} = null", [result]))
  } else {
    __replay(ctx, else_cap);
    __emit(ctx, string.format("{} = {};", [result, __c_of(else_value)]),
           string.format("{} = {}", [result, __ir_of(else_value)]))
  };
  __emit(ctx, string.format("{}:;", [l_end]),
         string.format("{}:", [l_end]));
  __temp_value(result)
};

;; while（stage0 lower_while / 09 §5.7）。要点：
;;   * 结果 t 必须在循环**之前**初始化：break 直接跳出口标签，会绕过出口处
;;     的赋值，否则 t 是未初始化的 C 局部变量；
;;   * 循环标签必须在降级循环体**之前**入栈，body 里的 break/continue 才
;;     看得到；
;;   * 标签取号顺序：l_start、l_end、l_break（注意 l_break 是第三个，
;;     continue 复用 l_start）。
let __lower_while = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, cond:Node, body:record[k:int, line:int, col:int, body:arr<Node>]]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let l_start = __new_label(ctx);
  let l_end = __new_label(ctx);
  let l_break = __new_label(ctx);
  vec.push(ctx.loops, record[ brk: l_break, cont: l_start,
                              save_depth: vec.len(ctx.saves_active) ]);
  let cond_cap = __capture(ctx);
  var cond = __lower_typed(st, ctx, node.cond);
  if cond.ty == 2 { cond = __box_value(cond) };
  __capture_end(ctx, cond_cap);
  let body_cap = __capture(ctx);
  let body_value = __lower_expr(st, ctx, node.body);
  __capture_end(ctx, body_cap);
  vec.pop(ctx.loops);
  let result = __new_temp(ctx);
  __emit(ctx, string.format("{} = nb_null();", [result]),
         string.format("{} = null", [result]));
  __emit(ctx, string.format("{}:;", [l_start]),
         string.format("{}:", [l_start]));
  __replay(ctx, cond_cap);
  var cond_test = string.format("!nb_truth({})", [__c_of(cond)]);
  if cond.ty == 1 { cond_test = string.format("!({})", [cond.c]) };
  __emit(ctx,
         string.format("if ({}) goto {};", [cond_test, l_end]),
         string.format("br_false {} {}", [__ir_of(cond), l_end]));
  __replay(ctx, body_cap);
  if __is_temp(body_value) == 1 {
    __emit(ctx, string.format("(void){};", [body_value.c]),
           string.format("drop {}", [body_value.ir]))
  };
  __emit(ctx, string.format("goto {};", [l_start]),
         string.format("goto {}", [l_start]));
  __emit(ctx, string.format("{}:;", [l_end]),
         string.format("{}:", [l_end]));
  __emit(ctx, string.format("{}:;", [l_break]),
         string.format("{}:", [l_break]));
  __temp_value(result)
};

;; for（stage0 lower_for / 09 §5.8）。最复杂的一处，顺序逐行照抄：
;;   1. iter 表达式、len/index/item 三个临时变量；
;;   2. 循环变量与循环体局部名**共用一个块**（frame），循环变量槽位 0；
;;   3. 四个标签：start、cont、end、break；
;;   4. body 整段 capture（含 save/scope 进出、slot_set、尾表达式 drop）；
;;   5. 骨架：len = iter_len; index = 0; result = null;
;;      start:; if (index >= len) goto end; item = iter_at(iter,index);
;;      <body>; cont:; index = index + 1; goto start; end:; break:;
;; 注意 continue 跳 cont（推进迭代变量）而不是 start，否则死循环。
let __lower_for = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, mode:str, name:str, iter:Node, body:record[k:int, line:int, col:int, body:arr<Node>], types:arr<NodeType>?]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let iter_value = __lower_expr(st, ctx, node.iter);
  let length = __new_temp(ctx);
  let index = __new_temp(ctx);
  let item = __new_temp(ctx);

  let frame = __frame_new();
  let loop_entry = __frame_declare(frame, node.name, node.mode == "let", null,
                                   "", null);
  let body = node.body.body;
  var i = 0;
  while i < array.len(body) {
    let stmt = array.at(body, i);
    if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
      __declare(st, frame, stmt.name, stmt.k == ast.K_LET, stmt.value)
    };
    i = i + 1
  };

  let l_start = __new_label(ctx);
  let l_cont = __new_label(ctx);
  let l_end = __new_label(ctx);
  let l_break = __new_label(ctx);
  vec.push(ctx.loops, record[ brk: l_break, cont: l_cont,
                              save_depth: vec.len(ctx.saves_active) ]);
  let body_cap = __capture(ctx);
  let save = __new_save(ctx);
  let lambdas_before = st.lambdas;
  vec.push(ctx.scopes, frame);
  vec.push(ctx.saves_active, save);
  ;; 循环变量在每轮开头写进槽位 0（09 §5.8 模板）。
  ;; 循环变量每轮重写同一个槽位，它是 for 自己声明的绑定（不会是 `let`）。
  __emit(ctx,
         string.format("nbx_sset(cur, 0, {}, {});",
                       [loop_entry.idx, item]),
         string.format("slot_set 0 {} {}", [loop_entry.idx, item]));
  let prefix = __prefix_len(node.body);
  i = 0;
  while i < prefix {
    __lower_stmt(st, ctx, array.at(body, i));
    i = i + 1
  };
  let body_value = __block_tail(st, ctx, node.body);
  vec.pop(ctx.saves_active);
  vec.pop(ctx.scopes);
  var escape = 0;
  if st.lambdas != lambdas_before { escape = 1 };
  let enter = __scope_enter(ctx, frame, save, escape);
  ;; 收尾两行照旧落在 body_cap 里，然后把「建作用域 + 块体 + 收尾」拼成
  ;; 真正要插回循环骨架的那一段（stage0 用 list.insert(0, …) 干同一件事）。
  __emit(ctx, string.format("cur = {};", [save]),
         string.format("cur = {}", [save]));
  if __is_temp(body_value) == 1 {
    __emit(ctx, string.format("(void){};", [body_value.c]),
           string.format("drop {}", [body_value.ir]))
  };
  let head = vec.new();
  vec.push(head, string.format("NScope *{} = cur;", [save]));
  vec.push(head, string.format("cur = {};", [enter.c]));
  let head_ir = vec.new();
  vec.push(head_ir, string.format("{} = cur", [save]));
  vec.push(head_ir, enter.ir);
  let tail_lines = vec.to_array(body_cap.lines);
  var t = 0;
  while t < array.len(tail_lines) {
    vec.push(head, array.at(tail_lines, t));
    t = t + 1
  };
  let tail_ir = vec.to_array(body_cap.ir);
  t = 0;
  while t < array.len(tail_ir) {
    vec.push(head_ir, array.at(tail_ir, t));
    t = t + 1
  };
  body_cap.lines = head;
  body_cap.ir = head_ir;
  __capture_end(ctx, body_cap);
  vec.pop(ctx.loops);

  let fr_rows = map.get(st.auto_types, string.format("fr:{}:{}:{}", [st.module_name, node.line, node.col]));
  if fr_rows is not null and array.len(fr_rows) > 0 {
    let fr_row = array.at(fr_rows, 0);
    let tr_name = array.at(fr_row, 0);
    if tr_name == "wire" {
      let wl = __new_temp(ctx);
      let result = __new_temp(ctx);
      __emit(ctx, string.format("{} = nb_null();", [result]),
             string.format("{} = null", [result]));
      __emit(ctx, string.format("{}:;", [l_start]),
             string.format("{}:", [l_start]));
      __emit(ctx, string.format("{} = nb_field({}, \"len\", 3);", [wl, __c_of(iter_value)]),
             string.format("{} = wire_len {}", [wl, __ir_of(iter_value)]));
      __emit(ctx,
             string.format("if ({}.u.i <= 0LL) goto {};", [wl, l_end]),
             string.format("br_le {} 0 {}", [wl, l_end]));
      __emit(ctx, string.format("{} = nb_wire_pop({});", [item, __c_of(iter_value)]),
             string.format("{} = wire_pop {}", [item, __ir_of(iter_value)]));
      __replay(ctx, body_cap);
      __emit(ctx, string.format("{}:;", [l_cont]),
             string.format("{}:", [l_cont]));
      __emit(ctx, string.format("goto {};", [l_start]),
             string.format("goto {}", [l_start]));
      __emit(ctx, string.format("{}:;", [l_end]),
             string.format("{}:", [l_end]));
      __emit(ctx, string.format("{}:;", [l_break]),
             string.format("{}:", [l_break]));
      return __temp_value(result)
    };
    let concrete_t = __lt_subst(array.at(fr_row, 1));
    let fn_t = map.get(__impl_fns, string.format("{}:{}:next", [tr_name, concrete_t]));
    if fn_t != null {
      let fn_target<str> = fn_t;
      let result = __new_temp(ctx);
      let opt_tmp = __new_temp(ctx);
      let slot = __new_argv_slot(ctx, 1);
      __emit(ctx, string.format("{} = nb_null();", [result]),
             string.format("{} = null", [result]));
      __emit(ctx, string.format("{}:;", [l_start]),
             string.format("{}:", [l_start]));
      __emit(ctx, string.format("{}[0] = {};", [slot, __c_of(iter_value)]),
             string.format("{}[0] = {}", [slot, __ir_of(iter_value)]));
      __emit(ctx, string.format("{} = {}(NULL, {}, 1);", [opt_tmp, fn_target, slot]),
             string.format("{} = tcall {} 1", [opt_tmp, fn_target]));
      __emit(ctx,
             string.format("if (nbx_unbox_i(nb_field({}, \"has\", 3)) == 0) goto {};",
                           [opt_tmp, l_end]),
             string.format("br_opt_none {} {}", [opt_tmp, l_end]));
      __emit(ctx,
             string.format("{} = nb_field({}, \"value\", 5);", [item, opt_tmp]),
             string.format("{} = opt_val {}", [item, opt_tmp]));
      __replay(ctx, body_cap);
      __emit(ctx, string.format("{}:;", [l_cont]),
             string.format("{}:", [l_cont]));
      __emit(ctx, string.format("goto {};", [l_start]),
             string.format("goto {}", [l_start]));
      __emit(ctx, string.format("{}:;", [l_end]),
             string.format("{}:", [l_end]));
      __emit(ctx, string.format("{}:;", [l_break]),
             string.format("{}:", [l_break]));
      return __temp_value(result)
    }
  };

  let result = __new_temp(ctx);
  __emit(ctx,
         string.format("{} = nb_iter_len({});", [length, __c_of(iter_value)]),
         string.format("{} = iter_len {}", [length, __ir_of(iter_value)]));
  __emit(ctx, string.format("{} = nb_int(0);", [index]),
         string.format("{} = int 0", [index]));
  __emit(ctx, string.format("{} = nb_null();", [result]),
         string.format("{} = null", [result]));
  __emit(ctx, string.format("{}:;", [l_start]),
         string.format("{}:", [l_start]));
  __emit(ctx,
         string.format("if ({}.u.i >= {}.u.i) goto {};",
                       [index, length, l_end]),
         string.format("br_ge {} {} {}", [index, length, l_end]));
  __emit(ctx,
         string.format("{} = nb_iter_at({}, {});",
                       [item, __c_of(iter_value), index]),
         string.format("{} = iter_at {} {}",
                       [item, __ir_of(iter_value), index]));
  __replay(ctx, body_cap);
  __emit(ctx, string.format("{}:;", [l_cont]),
         string.format("{}:", [l_cont]));
  __emit(ctx, string.format("{} = nb_add({}, nb_int(1));", [index, index]),
         string.format("{} = add {} int 1", [index, index]));
  __emit(ctx, string.format("goto {};", [l_start]),
         string.format("goto {}", [l_start]));
  __emit(ctx, string.format("{}:;", [l_end]),
         string.format("{}:", [l_end]));
  __emit(ctx, string.format("{}:;", [l_break]),
         string.format("{}:", [l_break]));
  __temp_value(result)
};

;; match 模式 → C 判定表达式（stage0 match_condition）；`_` 返回 null
;; 表示永远命中。判定不走 nb_eq：先比类型再比值（01 §4.3、09 §5.9）。
let __match_condition = lmb (let pattern<Node>,  let subject_c<str>)<str?> {
  if pattern.k == ast.K_WILD { return null };
  if pattern.k == ast.K_INT {
    return string.format("nb_match_int({}, {})",
                         [subject_c, __c_int(pattern.val)])
  };
  if pattern.k == ast.K_FLOAT {
    return string.format("nb_match_float({}, {})",
                         [subject_c, __c_float(pattern.val)])
  };
  if pattern.k == ast.K_STR {
    return string.format("nb_match_str({}, {}, {})",
                         [subject_c, __cstr(pattern.val),
                          array.len(pattern.val)])
  };
  if pattern.k == ast.K_NULL {
    return string.format("nb_match_null({})", [subject_c])
  };
  diag.panic("bad match pattern");
  ""
};

;; match（stage0 lower_match / 09 §5.9）：降级成 if 链。
;; 要点：
;;   * 所有 branch 的 guard/body 先全部降级（capture），再统一生成骨架；
;;   * `_` 模式没有判定行，直接进 body；没有 `_` 时链尾是 t = null；
;;   * guard 的跳转 IR 行 stage0 用的是 **C 文本**（c_of 而不是 ir_of），
;;     照抄——这里不是笔误，改了快照就对不上。
let __lower_match = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, subject:Node, arms:arr<record[k:int, pattern:Node, guard:Node?, body:Node]>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let subject = __lower_expr(st, ctx, node.subject);
  let arms = vec.new();
  var i = 0;
  while i < array.len(node.arms) {
    let arm = array.at(node.arms, i);
    var guard<record[kind:str, c:str, ir:str, ty:int]> = __zero_atom;
    var guard_cap<record[lines:vec<str>, ir:vec<str>, old_lines:vec<str>, old_ir:vec<str>]> = __zero_cap;
    var has_guard<int> = 0;
    if arm.guard is not null {
      guard_cap = __capture(ctx);
      guard = __lower_expr(st, ctx, arm.guard);
      __capture_end(ctx, guard_cap);
      has_guard = 1
    };
    let body_cap = __capture(ctx);
    let body_value = __lower_expr(st, ctx, arm.body);
    __capture_end(ctx, body_cap);
    vec.push(arms, record[ pattern: arm.pattern, has_guard: has_guard,
                           guard_cap: guard_cap, guard: guard,
                           body_cap: body_cap, body_value: body_value ]);
    i = i + 1
  };
  let result = __new_temp(ctx);
  let l_end = __new_label(ctx);
  let arm_list = vec.to_array(arms);
  i = 0;
  while i < array.len(arm_list) {
    let arm = array.at(arm_list, i);
    let next_label = __new_label(ctx);
    let condition = __match_condition(arm.pattern, __c_of(subject));
    if condition != null {
      __emit(ctx,
             string.format("if (!{}) goto {};", [condition, next_label]),
             string.format("br_false {} {}", [condition, next_label]))
    };
    if arm.has_guard == 1 {
      __replay(ctx, arm.guard_cap);
      __emit(ctx,
             string.format("if (!nb_truth({})) goto {};",
                           [__c_of(arm.guard), next_label]),
             string.format("br_false {} {}", [__c_of(arm.guard), next_label]))
    };
    __replay(ctx, arm.body_cap);
    __emit(ctx,
           string.format("{} = {};", [result, __c_of(arm.body_value)]),
           string.format("{} = {}", [result, __ir_of(arm.body_value)]));
    __emit(ctx, string.format("goto {};", [l_end]),
           string.format("goto {}", [l_end]));
    __emit(ctx, string.format("{}:;", [next_label]),
           string.format("{}:", [next_label]));
    i = i + 1
  };
  __emit(ctx, string.format("{} = nb_null();", [result]),
         string.format("{} = null", [result]));
  __emit(ctx, string.format("{}:;", [l_end]),
         string.format("{}:", [l_end]));
  __temp_value(result)
};

;; lmb（stage0 lower_lambda / 09 §5.10）。函数体单独降级成 fn_<k>（新 FnCtx），
;; 然后在外层 ctx 里建闭包：
;;   * fn id 按**遇到该 lmb 的顺序**分配（深度优先，所以外层先编号）；
;;   * 内层作用域链 = 外层的 scopes + 自己的块，depth 就从链尾算（闭包捕获
;;     的块在 parent 链上，09 §2）；
;;   * 实参在块入口先 def 后 set（值来自 argv[i]）；
;;   * 没有形参时补一行 (void)argv; 消 warning。
let __builtin_ret_ty = lmb (let sym<str?>)<int> {
  if sym == "nb_len" or sym == "nb_to_int" { return 1 };
  if sym == "nb_to_float" or sym == "nb_parse_float" { return 2 };
  0
};

;; 安全简单类型：只接受字面量 / 已去装箱局部 Sym / 纯算术 / 比较 / 逻辑 /
;; 已知返回 int/float 的原语直调。用于解决局部量初始化式类型（v3.61）。
let __ann_scalar_ty = lmb (let types<arr<NodeType>?>)<int> {
  if types is null { return 0 };
  if array.len(types) != 1 { return 0 };
  let t = array.at(types, 0);
  if t.nullable == 1 { return 0 };
  var nm = t.name;
  let m = map.get(__lt_params, nm);
  if m != null { let ms = m; nm = ms };
  if nm == "int" { return 1 };
  if nm == "float" { return 2 };
  0
};

let __simple_expr_ty = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let frame<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>,  let node<Node>)<int> {
  if node.k == ast.K_INT { return 1 };
  if node.k == ast.K_FLOAT { return 2 };
  if node.k == ast.K_CAST {
    var cn = node.type.name;
    let cm = map.get(__lt_params, cn);
    if cm != null { let cms = cm; cn = cms };
    if cn == "int" { return 1 };
    if cn == "float" { return 2 };
    return 0
  };
  if node.k == ast.K_SYM {
    let en = map.get(frame.table, node.name);
    if en is not null { return en.unbox };
    let found = __lookup(ctx, node.name);
    if found.found == 1 { return found.entry.unbox };
    return 0
  };
  if node.k == ast.K_UNARY {
    if node.op == "-" { return __simple_expr_ty(st, ctx, frame, node.x) };
    if node.op == "not" or node.op == "~" { return 1 };
    return 0
  };
  if node.k == ast.K_BINARY {
    let op = node.op;
    let lt = __simple_expr_ty(st, ctx, frame, node.l);
    let rt = __simple_expr_ty(st, ctx, frame, node.r);
    if (op == "+" or op == "-" or op == "*") and lt > 0 and rt > 0 {
      if lt == 2 or rt == 2 { return 2 };
      return 1
    };
    return 0
  };
  if node.k == ast.K_COMPARE or node.k == ast.K_LOGICAL { return 1 };
  if node.k == ast.K_CALL {
    let sym = __direct_sym(st, ctx, node.callee);
    if sym != null {
      if __builtin_arity(sym, array.len(node.args)) == 1 {
        return __builtin_ret_ty(sym)
      }
    };
    return 0
  };
  0
};

;; v3.64：记录字面量栈分配（非逃逸 local let）——
;; 通用 AST 遍历检查 name 的 Sym 使用是否只作为 Field 的 receiver。
;; 只要有一次非 Field receiver 使用（传参/赋值/返回/容器/调用等）就视为逃逸。
let __scan_escape_list = lmb (let xs<arr<Node>>, let name<str>, let state<record[escapes:int]>)<null> {
  var i = 0;
  while i < array.len(xs) {
    __scan_escape(array.at(xs, i), name, state);
    i = i + 1
  };
  null
};

let __scan_escape = lmb (let node<Node>,  let name<str>,  let state<record[escapes:int]>)<null> {
  if node.k == ast.K_FIELD {
    let recv = node.recv;
    if recv.k == ast.K_SYM {
      if recv.name == name { return null }
    }
  };
  if node.k == ast.K_SYM {
    if node.name == name {
      state.escapes = 1;
      return null
    };
    return null
  };
  if node.k == ast.K_ARRAY { __scan_escape_list(node.elements, name, state) }
  else if node.k == ast.K_ASSIGN {
    __scan_escape(node.target, name, state);
    __scan_escape(node.value, name, state)
  } else if node.k == ast.K_BINARY or node.k == ast.K_LOGICAL or node.k == ast.K_COMPARE {
    __scan_escape(node.l, name, state);
    __scan_escape(node.r, name, state)
  } else if node.k == ast.K_BLOCK { __scan_escape_list(node.body, name, state) }
  else if node.k == ast.K_CALL {
    let callee = node.callee;
    if callee.k == ast.K_FIELD and array.len(node.args) == 1 {
      let cn = callee.name;
      if cn == "is_some" or cn == "is_none" or cn == "is_ok" or cn == "is_err" {
        let a0 = array.at(node.args, 0);
        if a0.k == ast.K_SYM and a0.name == name {
          __scan_escape(callee, name, state);
          return null
        }
      }
    };
    __scan_escape(callee, name, state);
    __scan_escape_list(node.args, name, state)
  } else if node.k == ast.K_CAST { __scan_escape(node.value, name, state) }
  else if node.k == ast.K_EXPR_STMT { __scan_escape(node.expr, name, state) }
  else if node.k == ast.K_FIELD { __scan_escape(node.recv, name, state) }
  else if node.k == ast.K_FOR {
    __scan_escape(node.iter, name, state);
    __scan_escape_list(node.body.body, name, state)
  } else if node.k == ast.K_IF {
    __scan_escape(node.cond, name, state);
    __scan_escape_list(node.then.body, name, state);
    let els = node.els;
    if els is not null { __scan_escape(els, name, state) }
  } else if node.k == ast.K_INDEX {
    __scan_escape(node.recv, name, state);
    __scan_escape(node.index, name, state)
  } else if node.k == ast.K_LAMBDA { __scan_escape_list(node.body.body, name, state) }
  else if node.k == ast.K_LET or node.k == ast.K_VAR {
    __scan_escape(node.value, name, state)
  } else if node.k == ast.K_MATCH {
    __scan_escape(node.subject, name, state);
    let arms = node.arms;
    var i = 0;
    while i < array.len(arms) {
      let arm = array.at(arms, i);
      __scan_escape(arm.pattern, name, state);
      let guard = arm.guard;
      if guard is not null { __scan_escape(guard, name, state) };
      __scan_escape(arm.body, name, state);
      i = i + 1
    }
  } else if node.k == ast.K_RECORD {
    let rfs = node.fields;
    var i = 0;
    while i < array.len(rfs) {
      __scan_escape(array.at(rfs, i).value, name, state);
      i = i + 1
    }
  } else if node.k == ast.K_RETURN {
    let value = node.value;
    if value is not null { __scan_escape(value, name, state) }
  } else if node.k == ast.K_UNARY { __scan_escape(node.x, name, state) }
  else if node.k == ast.K_WHILE {
    __scan_escape(node.cond, name, state);
    __scan_escape_list(node.body.body, name, state)
  };
  null
};

let __name_escapes = lmb (let body<Node>,  let name<str>)<int> {
  let state = record[ escapes: 0 ];
  __scan_escape(body, name, state);
  state.escapes
};

let __lower_lambda_one = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, params:arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>, body:record[k:int, line:int, col:int, body:arr<Node>], has_lmb:int, ret_types:arr<NodeType>?, generics:arr<str>, generic_bounds:arr<arr<NodeType>>]>,  let forced<arr<str>>, 
                              let make_closure<int>)<record[id:int, value:record[kind:str, c:str, ir:str, ty:int]]> {
  let fn_id = st.next_fn;
  st.next_fn = st.next_fn + 1;
  let fn_ctx = __ctx_new(string.format("fn_{}", [fn_id]));

  let frame = __frame_new();
  ;; v3.51：函数体里没有嵌套 lmb 时，顶层绑定不会被闭包捕获，直接放 C 局部
  ;; 变量（参数/顶层 let/var），省掉槽位寻址与 uninit 检查；外层 env 链保留
  ;; 一个空 NScope 以保持 depth 编号不变。
  var localized = 0;
  if node.has_lmb == 0 {
    localized = 1;
    frame.local_prefix = string.format("nbx_lv_{}", [fn_id]);
    fn_ctx.localize = 1
  };
  let param_entries = vec.new();
  var i = 0;
  while i < array.len(node.params) {
    let param = array.at(node.params, i);
    let pe = __frame_declare(frame, param.name, param.mode == "let", null,
                             "", null);
    pe.checked = 1;
    pe.line = param.line;
    pe.col = param.col;
    if localized == 1 {
      var pt = __ann_scalar_ty(param.types);
      if array.len(forced) > 0 {
        let ft = array.at(forced, i);
        if ft == "int" { pt = 1 }
        else if ft == "float" { pt = 2 }
        else { pt = 0 }
      };
      if pt > 0 { pe.unbox = pt }
    };
    vec.push(param_entries, pe);
    i = i + 1
  };
  let body = node.body.body;
  i = 0;
  while i < array.len(body) {
    let stmt = array.at(body, i);
    if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
      let de = __declare(st, frame, stmt.name, stmt.k == ast.K_LET, stmt.value);
      de.line = stmt.line;
      de.col = stmt.col
    };
    i = i + 1
  };
  if localized == 1 {
    i = 0;
    while i < array.len(body) {
      let stmt = array.at(body, i);
      if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
        var un = __ann_scalar_ty(stmt.types);
        if un == 0 {
          un = __simple_expr_ty(st, ctx, frame, stmt.value)
        };
        if un > 0 {
          let en = map.get(frame.table, stmt.name);
          if en is not null { en.unbox = un }
        }
      };
      i = i + 1
    };
    ;; v3.64：非逃逸 record 字面量栈分配候选。
    i = 0;
    while i < array.len(body) {
      let stmt = array.at(body, i);
      if stmt.k == ast.K_LET {
        let lv = stmt.value;
        if lv.k == ast.K_RECORD {
          if __name_escapes(node.body, stmt.name) == 0 {
            let en = map.get(frame.table, stmt.name);
            if en is not null and en.local != null {
              let names = vec.new();
              var fi = 0;
              while fi < array.len(lv.fields) {
                vec.push(names, array.at(lv.fields, fi).name);
                fi = fi + 1
              };
              en.stack_rec = 1;
              en.stack_n = array.len(lv.fields);
              en.stack_shape = __shape(fn_ctx, vec.to_array(names), 0)
            }
          }
        } else if lv.k == ast.K_CALL {
          let opt_op = __option_call(st, ctx, lv);
          if (opt_op == "some" and array.len(lv.args) == 1)
             or (opt_op == "none" and array.len(lv.args) == 0) {
            if __name_escapes(node.body, stmt.name) == 0 {
              let en = map.get(frame.table, stmt.name);
              if en is not null and en.local != null {
                if opt_op == "some" {
                  en.stack_rec = 2;
                  en.stack_n = 2;
                  en.stack_shape = __shape(fn_ctx, ["has", "value"], 0)
                } else {
                  en.stack_rec = 3;
                  en.stack_n = 1;
                  en.stack_shape = __shape(fn_ctx, ["has"], 0)
                }
              }
            }
          } else {
            let res_op = __result_call(st, ctx, lv);
            if (res_op == "ok" or res_op == "err") and array.len(lv.args) == 1 {
              if __name_escapes(node.body, stmt.name) == 0 {
                let en = map.get(frame.table, stmt.name);
                if en is not null and en.local != null {
                  if res_op == "ok" {
                    en.stack_rec = 4;
                    en.stack_n = 2;
                    en.stack_shape = __shape(fn_ctx, ["k", "value"], 0)
                  } else {
                    en.stack_rec = 5;
                    en.stack_n = 2;
                    en.stack_shape = __shape(fn_ctx, ["k", "error"], 0)
                  }
                }
              }
            }
          }
        }
      };
      i = i + 1
    };
    let n_le = vec.len(frame.entries);
    var li = 0;
    while li < n_le {
      let le = vec.get(frame.entries, li);
      if le.local != null {
        if le.stack_rec >= 1 {
          vec.push(fn_ctx.decls,
                   string.format("NbRec {}_r;", [le.local]));
          if le.stack_n > 0 {
            vec.push(fn_ctx.decls,
                     string.format("NbVal {}_v[{}];",
                                   [le.local, le.stack_n]))
          }
        };
        if le.unbox == 1 {
          vec.push(fn_ctx.decls,
                   string.format("int64_t {} = 0;", [le.local]))
        } else if le.unbox == 2 {
          vec.push(fn_ctx.decls,
                   string.format("double {} = 0.0;", [le.local]))
        } else if le.checked == 1 {
          vec.push(fn_ctx.decls, string.format("NbVal {};", [le.local]))
        } else {
          vec.push(fn_ctx.decls,
                   string.format("NbVal {} = {{NB_TAG_UNINIT, {{0}}}};",
                                 [le.local]))
        }
      };
      li = li + 1
    }
  };

  ;; 作用域链：外层 + 自己的块。fn_ctx.scopes 是独立 vec（stage0 用
  ;; list(outer.scopes) 复制），这样 fn_ctx 里 push/pop 不会动外层的栈。
  let n_outer = vec.len(ctx.scopes);
  i = 0;
  while i < n_outer {
    vec.push(fn_ctx.scopes, vec.get(ctx.scopes, i));
    i = i + 1
  };
  vec.push(fn_ctx.scopes, frame);

  let entries = vec.to_array(param_entries);
  var is_raw = 0;
  var ret_ty<int> = 0;
  let raw_sig_v<vec<int>> = vec.new();
  let raw_sig_s<vec<str>> = vec.new();
  if vec.len(ctx.scopes) == 1 and localized == 1 and array.len(entries) <= 6 {
    ret_ty = __ann_scalar_ty(node.ret_types);
    if array.len(entries) > 0 or ret_ty > 0 {
      var ri = 0;
      while ri < array.len(entries) {
        let pe = array.at(entries, ri);
        vec.push(raw_sig_v, pe.unbox);
        vec.push(raw_sig_s, string.format("{}", [pe.unbox]));
        ri = ri + 1
      };
      is_raw = 1;
      let fn_key = string.format("fn_{}", [fn_id]);
      map.put(__raw_sigs, fn_key, vec.to_array(raw_sig_v));
      map.put(__raw_ret, fn_key, ret_ty)
    }
  };

  ;; 先降级函数体，再决定这个每次调用都要建的作用域放栈还是 arena：
  ;; 函数体里出现过 lmb（含更深层）就可能捕获它（09 §2 v3.36）。
  st.lambdas = st.lambdas + 1;
  let lambdas_before = st.lambdas;
  let saved_ret_unbox = __cur_ret_unbox;
  if is_raw == 1 { __cur_ret_unbox = ret_ty } else { __cur_ret_unbox = 0 };
  let body_cap = __capture(fn_ctx);
  let prefix = __prefix_len(node.body);
  i = 0;
  while i < prefix {
    __lower_stmt(st, fn_ctx, array.at(body, i));
    i = i + 1
  };
  if is_raw == 1 and ret_ty > 0 {
    if __is_block_tail(node.body) == 1 {
      let last = array.at(node.body.body, array.len(node.body.body) - 1);
      if last.k == ast.K_EXPR_STMT {
        let tv = __lower_typed(st, fn_ctx, last.expr);
        if ret_ty == 1 {
          __emit(fn_ctx, string.format("return {};", [__coerce_i(tv)]),
                 string.format("ret {}", [__ir_of(tv)]))
        } else {
          __emit(fn_ctx, string.format("return {};", [__coerce_f(tv)]),
                 string.format("ret {}", [__ir_of(tv)]))
        }
      } else if ret_ty == 1 {
        __emit(fn_ctx, "return 0LL;", "ret 0")
      } else {
        __emit(fn_ctx, "return 0.0;", "ret 0.0")
      }
    } else if ret_ty == 1 {
      __emit(fn_ctx, "return 0LL;", "ret 0")
    } else {
      __emit(fn_ctx, "return 0.0;", "ret 0.0")
    }
  } else {
    let result = __new_temp(fn_ctx);
    let value = __block_tail(st, fn_ctx, node.body);
    let okt_key = string.format("okt:{}:{}:{}", [st.module_name, node.line, node.col]);
    let okt_rows = map.get(st.auto_types, okt_key);
    if okt_rows is not null and array.len(okt_rows) > 0 {
      __emit(fn_ctx, string.format("{} = nb_rec_new(2);", [result]), "rec_new 2");
      __emit(fn_ctx, string.format("nb_rec_key({}, 0, \"k\", 1);", [result]), "rec_key k");
      __emit(fn_ctx, string.format("nb_rec_put({}, 0, nb_int(0LL));", [result]), "rec_put k 0");
      __emit(fn_ctx, string.format("nb_rec_key({}, 1, \"value\", 5);", [result]), "rec_key value");
      __emit(fn_ctx, string.format("nb_rec_put({}, 1, {});", [result, __c_of(value)]),
             string.format("rec_put value {}", [__ir_of(value)]));
      __emit(fn_ctx, string.format("return {};", [result]),
             string.format("ret {}", [result]))
    } else {
      __emit(fn_ctx, string.format("{} = {};", [result, __c_of(value)]),
             string.format("{} = {}", [result, __ir_of(value)]));
      __emit(fn_ctx, string.format("return {};", [result]),
             string.format("ret {}", [result]))
    }
  };
  __cur_ret_unbox = saved_ret_unbox;
  __capture_end(fn_ctx, body_cap);
  vec.pop(fn_ctx.scopes);

  if is_raw == 1 {
    let escope = __local_scope(fn_ctx, "NULL");
    __emit(fn_ctx,
           string.format("NScope *cur = {};", [escope.c]), escope.ir);
    __emit(fn_ctx, "(void)cur;", "(void)cur");
    i = 0;
    while i < array.len(entries) {
      let entry = array.at(entries, i);
      __emit(fn_ctx,
             string.format("{} = p{};", [entry.local, i]),
             string.format("slot_set 0 {} p {}", [entry.idx, i]));
      i = i + 1
    };
    __replay(fn_ctx, body_cap);
    fn_ctx.name = string.format("raw:{}:fn_{}_raw:{}",
                                [ret_ty, fn_id, string.join(vec.to_array(raw_sig_s), ",")]);
    let raw_id = st.next_fn;
    st.next_fn = st.next_fn + 1;
    let raw_base = __finish(fn_ctx);
    vec.push(st.fns, __fn_record(raw_base, raw_id, st.module_file_id,
                                 node.line, node.col, array.len(node.params)));
    let wrap_ctx = __ctx_new(string.format("fn_{}", [fn_id]));
    __emit(wrap_ctx, "(void)env;", "(void)env");
    if array.len(node.params) == 0 {
      __emit(wrap_ctx, "(void)argv;", "(void)argv")
    };
    __emit(wrap_ctx,
           string.format("nb_arity(argc, {});", [array.len(node.params)]),
           string.format("arity {}", [array.len(node.params)]));
    let wargs<vec<str>> = vec.new();
    i = 0;
    while i < array.len(entries) {
      let entry = array.at(entries, i);
      if entry.unbox == 1 {
        vec.push(wargs, string.format("nbx_unbox_i(argv[{}])", [i]))
      } else if entry.unbox == 2 {
        vec.push(wargs, string.format("nbx_unbox_f(argv[{}])", [i]))
      } else {
        vec.push(wargs, string.format("argv[{}]", [i]))
      };
      i = i + 1
    };
    let wcall = string.format("fn_{}_raw({})",
                              [fn_id, string.join(vec.to_array(wargs), ", ")]);
    if ret_ty == 1 {
      __emit(wrap_ctx, string.format("return nb_int({});", [wcall]),
             string.format("ret raw fn_{}", [fn_id]))
    } else if ret_ty == 2 {
      __emit(wrap_ctx, string.format("return nb_float({});", [wcall]),
             string.format("ret raw fn_{}", [fn_id]))
    } else {
      __emit(wrap_ctx, string.format("return {};", [wcall]),
             string.format("ret raw fn_{}", [fn_id]))
    };
    let wrap_base = __finish(wrap_ctx);
    vec.push(st.fns, __fn_record(wrap_base, fn_id, st.module_file_id,
                                 node.line, node.col, array.len(node.params)))
  } else {
    if localized == 1 {
      let escope = __local_scope(fn_ctx, "env");
      __emit(fn_ctx,
             string.format("NScope *cur = {};", [escope.c]), escope.ir);
      __emit(fn_ctx, "(void)cur;", "(void)cur")
    } else {
      var escape = 0;
      if st.lambdas != lambdas_before { escape = 1 };
      let enter = __scope_enter(fn_ctx, frame, "env", escape);
      __emit(fn_ctx, string.format("NScope *cur = {};", [enter.c]), enter.ir);
      __emit(fn_ctx, "(void)cur;", "(void)cur")
    };
    if array.len(node.params) == 0 {
      __emit(fn_ctx, "(void)argv;", "(void)argv")
    };
    __emit(fn_ctx,
           string.format("nb_arity(argc, {});", [array.len(node.params)]),
           string.format("arity {}", [array.len(node.params)]));
    i = 0;
    while i < array.len(entries) {
      let entry = array.at(entries, i);
      if entry.local != null {
        if entry.unbox == 1 {
          __emit(fn_ctx,
                 string.format("{} = nbx_unbox_i(argv[{}]);",
                               [entry.local, i]),
                 string.format("slot_set 0 {} argv {}", [entry.idx, i]))
        } else if entry.unbox == 2 {
          __emit(fn_ctx,
                 string.format("{} = nbx_unbox_f(argv[{}]);",
                               [entry.local, i]),
                 string.format("slot_set 0 {} argv {}", [entry.idx, i]))
        } else {
          __emit(fn_ctx,
                 string.format("{} = argv[{}];", [entry.local, i]),
                 string.format("slot_set 0 {} argv {}", [entry.idx, i]))
        }
      } else {
        __emit(fn_ctx,
               string.format("nbx_sset(cur, 0, {}, argv[{}]);", [entry.idx, i]),
               string.format("slot_set 0 {} argv {}", [entry.idx, i]))
      };
      i = i + 1
    };
    __replay(fn_ctx, body_cap);

    let base = __finish(fn_ctx);
    vec.push(st.fns, __fn_record(base, fn_id, st.module_file_id, node.line,
                                 node.col, array.len(node.params)))
  };

  if make_closure == 0 { return record[ id: fn_id, value: __zero_atom ] };
  ;; 闭包值本身算在外层函数里（stage0: outer.temp / outer.emit）。
  let closure = __new_temp(ctx);
  __emit(ctx,
         string.format("{} = nb_closure_new((void *)fn_{}, cur, {});",
                       [closure, fn_id, array.len(node.params)]),
         string.format("{} = closure fn_{} {}",
                       [closure, fn_id, array.len(node.params)]));
  st.last_lambda = fn_id;
  record[ id: fn_id, value: __temp_value(closure) ]
};

let __type_name_of = lmb (let ty<NodeType>)<str> {
  if ty.nullable == 1 { return "" };
  let m = map.get(__lt_params, ty.name);
  if m != null {
    let ms = m;
    if ms == "int" or ms == "float" or ms == "str" { return ms };
    return ""
  };
  if ty.name == "int" or ty.name == "float" or ty.name == "str" {
    return ty.name
  };
  ""
};

let __spec_make = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, params:arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>, body:record[k:int, line:int, col:int, body:arr<Node>], has_lmb:int, ret_types:arr<NodeType>?, generics:arr<str>, generic_bounds:arr<arr<NodeType>>]>,  let domains<arr<arr<str>>>,  let idx<int>, 
                       let forced<vec<str>>,  let specs<map<str,str>>)<int> {
  if idx == array.len(domains) {
    let key = string.join(vec.to_array(forced), ",");
    let made = __lower_lambda_one(st, ctx, node, vec.to_array(forced), 0);
    map.put(specs, key, string.format("fn_{}", [made.id]));
    return 0
  };
  let dom = array.at(domains, idx);
  var j = 0;
  while j < array.len(dom) {
    vec.push(forced, array.at(dom, j));
    __spec_make(st, ctx, node, domains, idx + 1, forced, specs);
    vec.pop(forced);
    j = j + 1
  };
  0
};

let __lower_lambda = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, params:arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>, body:record[k:int, line:int, col:int, body:arr<Node>], has_lmb:int, ret_types:arr<NodeType>?, generics:arr<str>, generic_bounds:arr<arr<NodeType>>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let domains = vec.new();
  var can_spec = 1;
  var multi = 0;
  var akey = string.format("{}:{}:{}", [st.module_name, node.line, node.col]);
  if array.len(node.generics) > 0 {
    let gk = string.format("g:{}", [akey]);
    if map.has(st.auto_types, gk) == 1 { akey = gk }
  };
  let auto = map.get(st.auto_types, akey);
  ;; 显式泛型参数若带有限具体标量类型集约束（如 T: <int,float>），
  ;; 为每个具体类型生成专用版本（复用 auto_types 的 lower 特化机制）。
  let gdomain<map<str,arr<str>>> = map.new();
  if array.len(node.generics) > 0 {
    var gi = 0;
    while gi < array.len(node.generics) and gi < array.len(node.generic_bounds) {
      let gname = array.at(node.generics, gi);
      let bs = array.at(node.generic_bounds, gi);
      let names<vec<str>> = vec.new();
      var ok = 1;
      var bi = 0;
      while bi < array.len(bs) {
        let bty = array.at(bs, bi);
        let bn = __type_name_of(bty);
        if bn != "" {
          vec.push(names, bn)
        } else if map.has(__concept_dom, bty.name) == 1 {
          let cdm = map.get(__concept_dom, bty.name);
          if cdm is not null {
            let cda = cdm;
            var cqi = 0;
            while cqi < array.len(cda) {
              vec.push(names, array.at(cda, cqi));
              cqi = cqi + 1
            }
          } else {
            ok = 0
          }
        } else {
          ok = 0
        };
        bi = bi + 1
      };
      if ok == 1 and vec.len(names) > 0 {
        map.put(gdomain, gname, vec.to_array(names))
      };
      gi = gi + 1
    }
  };
  var i = 0;
  while i < array.len(node.params) {
    let p = array.at(node.params, i);
    let dom = vec.new();
    let pts_v = p.types;
    if pts_v is null {
      if auto is not null and i < array.len(auto) {
        let ad = array.at(auto, i);
        var j = 0;
        while j < array.len(ad) {
          let nm = array.at(ad, j);
          if nm == "int" or nm == "float" or nm == "str" {
            vec.push(dom, nm)
          } else {
            can_spec = 0
          };
          j = j + 1
        };
        if array.len(ad) > 1 { multi = 1 }
      } else {
        can_spec = 0
      }
    } else {
      let pts = pts_v;
      var j = 0;
      while j < array.len(pts) {
        let pt = array.at(pts, j);
        let nm = __type_name_of(pt);
        if nm != "" {
          vec.push(dom, nm)
        } else if pt.nullable == 0 and array.len(pt.args) == 0
                  and array.len(pt.fields) == 0 and map.has(gdomain, pt.name) == 1 {
          let gd = map.get(gdomain, pt.name);
          if gd is not null {
            let gda = gd;
            var qi = 0;
            while qi < array.len(gda) {
              vec.push(dom, array.at(gda, qi));
              qi = qi + 1
            }
          } else {
            can_spec = 0
          }
        } else if auto is not null and i < array.len(auto) {
          let ad = array.at(auto, i);
          var qi = 0;
          while qi < array.len(ad) {
            vec.push(dom, array.at(ad, qi));
            qi = qi + 1
          };
          if vec.len(dom) == 0 { can_spec = 0 } else { multi = 1 }
        } else {
          can_spec = 0
        };
        j = j + 1
      };
      if vec.len(dom) > 1 { multi = 1 }
    };
    vec.push(domains, vec.to_array(dom));
    i = i + 1
  };
  if can_spec == 1 and (multi == 1 or array.len(node.generics) > 0) {
    let specs = map.new();
    var ts_count = 0;
    if array.len(node.generics) > 0 {
      let fkey = string.format("g:{}:{}:{}", [st.module_name, node.line, node.col]);
      let tprefix = string.format("tg:{}:", [fkey]);
      let akeys = map.keys(st.auto_types);
      var tki = 0;
      while tki < array.len(akeys) {
        let ak = array.at(akeys, tki);
        if string.find(ak, tprefix, 0) == 0 {
          let rows_v = map.get(st.auto_types, ak);
          if rows_v is not null {
            let rrows = rows_v;
            let targs<vec<str>> = vec.new();
            var tri2 = 0;
            while tri2 < array.len(rrows) {
              let row = array.at(rrows, tri2);
              if array.len(row) > 0 { vec.push(targs, array.at(row, 0)) };
              tri2 = tri2 + 1
            };
            if vec.len(targs) == array.len(node.generics) {
              let tkey = string.join(vec.to_array(targs), ",");
              if map.has(specs, tkey) == 0 {
                let tmap<map<str,str>> = map.new();
                var tgi2 = 0;
                while tgi2 < vec.len(targs) {
                  map.put(tmap, array.at(node.generics, tgi2), vec.get(targs, tgi2));
                  tgi2 = tgi2 + 1
                };
                let forced2<vec<str>> = vec.new();
                var tp_i = 0;
                while tp_i < array.len(node.params) {
                  let pp = array.at(node.params, tp_i);
                  var fnm = "";
                  let ppts_v = pp.types;
                  if ppts_v is not null {
                    let ppts = ppts_v;
                    if array.len(ppts) == 1 {
                      let ppt = array.at(ppts, 0);
                      if map.has(tmap, ppt.name) == 1 {
                        let mv = map.get(tmap, ppt.name);
                        if mv != null { let mvs = mv; fnm = mvs }
                      } else {
                        fnm = __type_name_of(ppt)
                      }
                    }
                  };
                  vec.push(forced2, fnm);
                  tp_i = tp_i + 1
                };
                let oldmap = __lt_params;
                __lt_params = tmap;
                let made2 = __lower_lambda_one(st, ctx, node, vec.to_array(forced2), 0);
                __lt_params = oldmap;
                map.put(specs, tkey, string.format("fn_{}", [made2.id]));
                ts_count = ts_count + 1
              }
            }
          }
        };
        tki = tki + 1
      }
    };
    if ts_count == 0 or array.len(node.generics) == 0 {
      let forced = vec.new();
      __spec_make(st, ctx, node, vec.to_array(domains), 0, forced, specs)
    };
    let base_val = __lower_lambda_one(st, ctx, node, [], 1);
    st.last_specs = specs;
    return base_val.value
  };
  let base = __lower_lambda_one(st, ctx, node, [], 1);
  base.value
};

;; record 字面量（stage0 lower_record / 09 §5.12）：先降级所有字段值，再
;; new，再 key，再 put。注意顺序：值在前（临时变量编号决定于此），new 在后。
let __lower_record = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, fields:arr<record[name:str, value:Node, line:int, col:int]>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let values = vec.new();
  let names = vec.new();
  var i = 0;
  while i < array.len(node.fields) {
    vec.push(names, array.at(node.fields, i).name);
    vec.push(values,
             __lower_expr(st, ctx, array.at(node.fields, i).value));
    i = i + 1
  };
  let result = __new_temp(ctx);
  let shape = __shape(ctx, vec.to_array(names), 0);
  __emit(ctx,
         string.format("{} = nb_rec_new_shape_u(&{});", [result, shape]),
         string.format("{} = rec_new {}", [result, array.len(node.fields)]));
  let value_list = vec.to_array(values);
  i = 0;
  while i < array.len(value_list) {
    let value = array.at(value_list, i);
    __emit(ctx,
           string.format("nbx_rec_put_u({}, {}, {});",
                         [result, i, __c_of(value)]),
           string.format("{} rec_put {} {}", [result, i, __ir_of(value)]));
    i = i + 1
  };
  __temp_value(result)
};

;; 数组字面量（stage0 lower_array / 09 §5.12）：值先降级（保证左到右求值），
;; 再 nb_arr_new + 逐个 nb_arr_put。
let __lower_array = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<record[k:int, line:int, col:int, elements:arr<Node>]>)<record[kind:str, c:str, ir:str, ty:int]> {
  let values = vec.new();
  var i = 0;
  while i < array.len(node.elements) {
    vec.push(values,
             __lower_expr(st, ctx, array.at(node.elements, i)));
    i = i + 1
  };
  let result = __new_temp(ctx);
  __emit(ctx,
         string.format("{} = nb_arr_new_u({});",
                       [result, array.len(node.elements)]),
         string.format("{} = arr_new {}", [result, array.len(node.elements)]));
  let value_list = vec.to_array(values);
  i = 0;
  while i < array.len(value_list) {
    let value = array.at(value_list, i);
    __emit(ctx,
           string.format("nbx_arr_put_u({}, {}, {});",
                         [result, i, __c_of(value)]),
           string.format("{} arr_put {} {}", [result, i, __ir_of(value)]));
    i = i + 1
  };
  __temp_value(result)
};

;; ═══════════════════════════════════════════════════════════════════════
;; FFI glue 生成（stage0 lower.py 的 _glue_c_args / _return_conversion /
;; _bind_func_glue / _bind_op_glue / _value_conversion / _emit_glue /
;; _bind_arity / _bind_who / _glue_arity / _is_close_like / value_getter）
;;
;; 07 §8 的规定：
;;   * 每个绑定生成两个静态 C 函数：nb_c_<mangled>_g<idx>（做角色转换并调 C
;;     符号）与 nb_wrap_<mangled>_g<idx>（三行闭包 ABI 适配器）；
;;   * <idx> 是"模块内全部带编号绑定按源码位置升序"的编号，见 __index_bindings；
;;   * c_bind_value 不占 <idx>，单独生成 nb_v_<sanitized> 零参 getter。
;; 这些文本会原样进产物（emit_c 只是拼接），所以模板一个字符都不能差。
;; ═══════════════════════════════════════════════════════════════════════

;; vec 追加（把 src 的全部元素 push 到 dst）。glue 生成里到处是"拼一段"。
let __append_vec = lmb (let dst<vec<str>>, let src<vec<str>>)<null> {
  let arr<arr<str>> = vec.to_array(src);
  var i<int> = 0;
  while i < array.len(arr) {
    vec.push(dst, array.at(arr, i));
    i = i + 1
  }
};

let __all_value_params = lmb (let node<record[k:int, line:int, col:int, symbol:str, params:arr<str>, ret:str]>)<int> {
  var i = 0;
  while i < array.len(node.params) {
    if array.at(node.params, i) != "value" { return 0 };
    i = i + 1
  };
  1
};

let __builtin_arity = lmb (let sym<str?>, let argc<int>)<int> {
  if sym == "nb_len" and argc == 1 { return 1 };
  if sym == "nb_at" and argc == 2 { return 1 };
  if sym == "nb_filled" and argc == 2 { return 1 };
  if sym == "nb_arr_grow" and argc == 2 { return 1 };
  if sym == "nb_slice" and argc == 3 { return 1 };
  if sym == "nb_keys" and argc == 1 { return 1 };
  if sym == "nb_join" and argc == 2 { return 1 };
  if sym == "nb_join_n" and argc == 3 { return 1 };
  if sym == "nb_character" and argc == 1 { return 1 };
  if sym == "nb_from_bytes" and argc == 3 { return 1 };
  if sym == "nb_parse_float" and argc == 1 { return 1 };
  if sym == "nb_to_string_float" and argc == 1 { return 1 };
  if sym == "nb_type_of" and argc == 1 { return 1 };
  if sym == "nb_to_float" and argc == 1 { return 1 };
  if sym == "nb_to_int" and argc == 1 { return 1 };
  if sym == "nb_file_exists" and argc == 1 { return 1 };
  if sym == "nb_read_fd" and argc == 2 { return 1 };
  if sym == "nb_isatty" and argc == 1 { return 1 };
  if sym == "nb_environment" and argc == 1 { return 1 };
  if sym == "nb_arguments" and argc == 0 { return 1 };
  if sym == "nb_set_at" and argc == 3 { return 1 };
  if sym == "nb_vec_to_arr" and argc == 2 { return 1 };
  if sym == "nb_is_str" and argc == 1 { return 1 };
  if sym == "nb_format_ok" and argc == 2 { return 1 };
  if sym == "nb_format_fast" and argc == 3 { return 1 };
  0
};

;; 降级一个绑定表达式（stage0 lower_bind_func）：先生成 glue，再在当前位置
;; 建闭包。注意 glue 的生成是**副作用**（写 st.glue），返回的闭包只是引用
;; wrap 函数。
let __lower_bind_func = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let ctx<record[name:str, lines:vec<str>, ir:vec<str>, temps:int, argv:vec<record[name:str, size:int]>, labels:int, saves:int, scopes:vec<record[entries:vec<record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, table:map<str,record[name:str, frozen:int, idx:int, getter:str?, imp:str, direct:str?, shape:arr<str>, local:str?, checked:int, fn_id:int, fn_ref:str?, fn_specs:map<str,str>, line:int, col:int, unbox:int, init_name:str?, cb_sym:str?, stack_rec:int, stack_shape:str?, stack_n:int]>, count:int, local_prefix:str?]>, loops:vec<record[brk:str, cont:str, save_depth:int]>, saves_active:vec<str>, statics:vec<str>, decls:vec<str>, tables:int, stacked:int, lits:int, caches:int, shapes:int, localize:int, local_blocks:int]>,  let node<Node>)<record[kind:str, c:str, ir:str, ty:int]> {
  let made = __make_glue(st, node);
  ;; 记下来给 __lower_stmt 用：`let f = c_bind_func(...)` 的调用点可以直调。
  st.last_glue = made.glue;
  if node.k == ast.K_BIND_FUNC { st.last_bind_sym = node.symbol } else {
    st.last_bind_sym = null
  };
  let closure = __new_temp(ctx);
  __emit(ctx,
         string.format("{} = nb_closure_new((void *){}, cur, {});",
                       [closure, made.wrap, made.arity]),
         string.format("{} = closure {} {}",
                       [closure, made.wrap, made.arity]));
  __temp_value(closure)
};

;; 生成一个绑定的 glue 与 wrap（stage0 Lowerer.make_glue）。
;; 名字里的 <idx> 从 glue_indices 取：stage0 用 id(node) 做键，这里用
;; (line,col)——见 __index_bindings 的说明。
let __make_glue = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let node<Node>)<record[glue:str, wrap:str, arity:int]> {
  let marker = map.get(st.glue_indices, __pos_key(node));
  if marker == null {
    diag.panic("binding node missing from <idx> table")
  };
  let mangled = mangle(st.module_name);
  let glue_name = string.format("nb_c_{}_g{}", [mangled, marker]);
  let wrap_name = glue_name;
  __emit_glue(st.glue, glue_name, node);
  let arity = __bind_arity(node);
  record[ glue: glue_name, wrap: wrap_name, arity: arity ]
};

;; c_bind_value 的零参 getter（stage0 Lowerer.value_getter）。
;; 同名绑定只生成一份；同名但 (symbol,ret) 不同时加 _v1/_v2 确定性后缀
;; （07 §8：同一模块内同名 binding 只生成一份）。
let __value_getter = lmb (let st<record[module_name:str, module_file_id:int, module_exports:arr<str>, glue:vec<str>, fns:vec<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, next_fn:int, next_value:int, last_specs:map<str,str>, globals:vec<str>, global_names:vec<str>, glue_indices:map<str,int>, value_symbols:map<str,record[symbol:str, ret:str]>, export_index:map<str,arr<str>>, export_direct:map<str,map<str,str>>, field_types:map<str,int>, export_fn:map<str,map<str,str>>, export_sym:map<str,map<str,str>>, export_specs:map<str,map<str,map<str,str>>>, auto_types:map<str,arr<arr<str>>>, last_glue:str?, last_bind_sym:str?, last_lambda:int, here_line:int, here_col:int, release:int, lambdas:int]>,  let binding_key<str>,  let symbol<str>,  let ret<str>)<str> {
  let base = string.format("nb_v_{}", [__sanitize(binding_key)]);
  var name = base;
  var suffix = 1;
  while map.has(st.value_symbols, name) == 1 {
    let old = map.get(st.value_symbols, name);
    if old.symbol == symbol and old.ret == ret {
      return name
    };
    name = string.format("{}_v{}", [base, suffix]);
    suffix = suffix + 1
  };
  map.put(st.value_symbols, name, record[ symbol: symbol, ret: ret ]);

  let lines = vec.new();
  vec.push(lines, string.format("static NbVal {}(void) {{", [name]));
  ;; getter 体内就是"调一次 C 符号 + 按返回角色转换"，与 c_bind_func 的
  ;; 返回段共用同一个 __return_conversion（空 buffer：c_bind_value 不允许
  ;; bytes 角色，parser 已挡）。
  __append_vec(lines, __return_conversion("    ", symbol, ret, symbol,
                                          record[ kind: "", buf: "", extra: "" ]));
  vec.push(lines, "}");
  vec.push(lines, "");
  __append_vec(st.glue, lines);
  name
};

;; 语言侧元数（stage0 _bind_arity）：只有 BindField/Deref 是 1，写形式是 2，
;; c_bind_func 固定元数或 -1（含 rest），c_bind_alloc 是 0。
let __bind_arity = lmb (let node<Node>)<int> {
  if node.k == ast.K_BIND_FUNC { return __glue_arity(node) };
  if node.k == ast.K_BIND_FIELD or node.k == ast.K_BIND_DEREF { return 1 };
  if node.k == ast.K_BIND_FIELD_SET or node.k == ast.K_BIND_DEREF_SET { return 2 };
  0
};

;; glue 里角色错误消息的 <who>（stage0 _bind_who）：有 C 符号用符号，字段类
;; 用 "Type.field"，其余用 C 类型名。都转成 C 字符串字面量。
let __bind_who = lmb (let node<Node>)<str> {
  if node.k == ast.K_BIND_FUNC { return __cstr(node.symbol) };
  if node.k == ast.K_BIND_FIELD or node.k == ast.K_BIND_FIELD_SET {
    return __cstr(string.format("{}.{}", [node.ctype, node.field]))
  };
  if node.k == ast.K_BIND_ALLOC or node.k == ast.K_BIND_DEREF
     or node.k == ast.K_BIND_DEREF_SET {
    return __cstr(node.ctype)
  };
  ""
};

;; c_bind_func 的语言侧固定元数（stage0 _glue_arity）：有 rest 返回 -1，
;; 否则是"非 rest 参数"的个数（rest 本身不占语言侧形参）。
let __glue_arity = lmb (let node<record[k:int, line:int, col:int, symbol:str, params:arr<str>, ret:str]>)<int> {
  var fixed = 0;
  var has_rest = 0;
  var i = 0;
  while i < array.len(node.params) {
    if array.at(node.params, i) == "rest" {
      has_rest = 1
    } else {
      fixed = fixed + 1
    };
    i = i + 1
  };
  if has_rest == 1 { -1 } else { fixed }
};

;; 关闭类 C 函数（stage0 _CLOSE_LIKE）：调用成功后把实参 handle 的内部指针
;; 置 NULL，避免语言侧拿着悬垂指针二次 close（07 §6）。
;; 判定是"符号最后一个 '_' 之后的部分"是否命中名单。
let __is_close_like = lmb (let symbol<str>)<int> {
  let n<int> = array.len(symbol);
  var tail_start<int> = 0;
  var i<int> = 0;
  while i < n {
    if array.at(symbol, i) == 95 { tail_start = i + 1 };   ;; '_'
    i = i + 1
  };
  let tail<str> = string.slice(symbol, tail_start, n);
  if tail == "close" { return 1 };
  if tail == "fclose" { return 1 };
  if tail == "pclose" { return 1 };
  if tail == "closedir" { return 1 };
  if tail == "free" { return 1 };
  if tail == "munmap" { return 1 };
  if tail == "destroy" { return 1 };
  if tail == "release" { return 1 };
  0
};

;; 角色表 → C 实参提取代码 + 调用实参列表（stage0 _glue_c_args）。
;; 返回 record[ lines, args, handles, buffer ]：
;;   lines   —— nb_c_* 函数体开头的局部变量声明/取值（带 4 空格缩进）；
;;   args    —— 调 C 符号时按顺序拼的实参文本；
;;   handles —— handle 角色的变量名（关闭类要置空它们）；
;;   buffer  —— out_bytes/out_buf 的 record[kind, buf, extra]，给返回转换用。
;;
;; 角色语义见 07 §2。几个容易写错的点：
;;   * str 角色给 C 的是 (const void *, size_t) 两个实参；cstr 只给指针；
;;   * handle 角色传 `(h ? h->p : NULL)`，语言 null 就是 C 的 NULL；
;;   * out_bytes 的长度是 C 通过 size_t* 写回的；out_buf 的长度取 C 返回值；
;;   * rest 展开成 (av + n, n - n)，且**不消耗** lang（语言侧实参下标）。
let __glue_c_args = lmb (let node<record[k:int, line:int, col:int, symbol:str, params:arr<str>, ret:str]>)<record[lines:vec<str>, args:vec<str>, handles:vec<str>, buffer:record[kind:str, buf:str, extra:str]]> {
  let lines<vec<str>> = vec.new();
  let args<vec<str>> = vec.new();
  let handles<vec<str>> = vec.new();
  var buffer<record[kind:str, buf:str, extra:str]> = record[ kind: "", buf: "", extra: "" ];
  var lang = 0;
  var position = 0;
  while position < array.len(node.params) {
    let role = array.at(node.params, position);
    if role == "rest" {
      vec.push(args, string.format("av + {}", [lang]));
      vec.push(args, string.format("n - {}", [lang]))
    } else if role == "int" {
      let vname = string.format("x{}", [position]);
      vec.push(lines,
               string.format("    int64_t {} = nb_arg_int(av[{}], {});",
                             [vname, lang, __cstr(node.symbol)]));
      vec.push(args, vname);
      lang = lang + 1
    } else if role == "float" {
      let vname = string.format("x{}", [position]);
      vec.push(lines,
               string.format("    double {} = nb_arg_float(av[{}], {});",
                             [vname, lang, __cstr(node.symbol)]));
      vec.push(args, vname);
      lang = lang + 1
    } else if role == "str" {
      ;; Bytef* / uLongf* 这类外部原型先转 void*，长度单独传（07 §2）。
      let ptr = string.format("p{}", [position]);
      let length = string.format("l{}", [position]);
      vec.push(lines, string.format("    size_t {} = 0;", [length]));
      vec.push(lines,
               string.format("    const char *{} = nb_arg_str(av[{}], {}, &{});",
                             [ptr, lang, __cstr(node.symbol), length]));
      vec.push(args, string.format("(const void *){}", [ptr]));
      vec.push(args, length);
      lang = lang + 1
    } else if role == "cstr" {
      ;; 只认 NUL 的 API：只要指针，不要长度（07 §2）。length 仍要声明，
      ;; 因为 nb_arg_str 的接口就是三参。
      let ptr = string.format("p{}", [position]);
      let length = string.format("l{}", [position]);
      vec.push(lines, string.format("    size_t {} = 0;", [length]));
      vec.push(lines,
               string.format("    const char *{} = nb_arg_str(av[{}], {}, &{});",
                             [ptr, lang, __cstr(node.symbol), length]));
      vec.push(args, ptr);
      lang = lang + 1
    } else if role == "value" {
      let vname = string.format("x{}", [position]);
      vec.push(lines, string.format("    NbVal {} = av[{}];", [vname, lang]));
      vec.push(args, vname);
      lang = lang + 1
    } else if role == "handle" {
      let vname = string.format("h{}", [position]);
      vec.push(lines,
               string.format("    NbHandle *{} = nb_arg_handle(av[{}], {});",
                             [vname, lang, __cstr(node.symbol)]));
      vec.push(args, string.format("({} ? {}->p : NULL)", [vname, vname]));
      vec.push(handles, vname);
      lang = lang + 1
    } else if role == "out_bytes" {
      let cap = string.format("cap{}", [position]);
      let buf = string.format("buf{}", [position]);
      let length = string.format("clen{}", [position]);
      vec.push(lines,
               string.format("    int64_t {} = nb_arg_int(av[{}], {});",
                             [cap, lang, __cstr(node.symbol)]));
      vec.push(lines, string.format("    char *{} = nb_bytes_alloc({});",
                                    [buf, cap]));
      vec.push(lines, string.format("    size_t {} = (size_t){};",
                                    [length, cap]));
      vec.push(args, string.format("(void *){}", [buf]));
      vec.push(args, string.format("(void *)&{}", [length]));
      buffer = record[ kind: "out_bytes", buf: buf, extra: length ];
      lang = lang + 1
    } else if role == "out_buf" {
      ;; 容量是值，长度由 C 的返回值报（07 §2、§3）。
      let cap = string.format("cap{}", [position]);
      let buf = string.format("buf{}", [position]);
      vec.push(lines,
               string.format("    int64_t {} = nb_arg_int(av[{}], {});",
                             [cap, lang, __cstr(node.symbol)]));
      vec.push(lines, string.format("    char *{} = nb_bytes_alloc({});",
                                    [buf, cap]));
      vec.push(args, string.format("(void *){}", [buf]));
      vec.push(args, string.format("(size_t){}", [cap]));
      buffer = record[ kind: "out_buf", buf: buf, extra: cap ];
      lang = lang + 1
    } else if role == "int_ptr" {
      let vname = string.format("ptr{}", [position]);
      vec.push(lines,
               string.format("    int64_t *{} = (int64_t *)nb_arena_zero((int64_t)sizeof(int64_t));",
                             [vname]));
      vec.push(lines, string.format("    *{} = nb_arg_int(av[{}], {});",
                                    [vname, lang, __cstr(node.symbol)]));
      vec.push(args, vname);
      lang = lang + 1
    } else if role == "float_ptr" {
      let vname = string.format("ptr{}", [position]);
      vec.push(lines,
               string.format("    double *{} = (double *)nb_arena_zero((int64_t)sizeof(double));",
                             [vname]));
      vec.push(lines, string.format("    *{} = nb_arg_float(av[{}], {});",
                                    [vname, lang, __cstr(node.symbol)]));
      vec.push(args, vname);
      lang = lang + 1
    } else {
      diag.panic(string.format("bad parameter role '{}'", [role]))
    };
    position = position + 1
  };
  record[ lines: lines, args: args, handles: handles, buffer: buffer ]
};

;; 返回角色 → 一段 C 代码（含 return）（stage0 _return_conversion）。
;; indent 目前只有 "    "（getter 与 glue 都是 4 空格），但保留参数与 stage0
;; 一致，未来 emit 想换缩进只改调用点。
;; buffer 只在 ret == "bytes" 时有内容（kind 为空串表示无；out_bytes / out_buf）。
let __return_conversion = lmb (let indent<str>, let call<str>, let ret<str>, let symbol<str>,
                               let buffer<record[kind:str, buf:str, extra:str]>)<vec<str>> {
  let binding<str> = __cstr(symbol);
  let lines<vec<str>> = vec.new();
  if ret == "value" {
    vec.push(lines, string.format("{}NbVal rv = {};", [indent, call]));
    vec.push(lines, string.format("{}return rv;", [indent]))
  } else if ret == "int" {
    vec.push(lines,
             string.format("{}return nb_scalar_int((int64_t)({}));",
                           [indent, call]))
  } else if ret == "float" {
    vec.push(lines,
             string.format("{}return nb_scalar_float((double)({}));",
                           [indent, call]))
  } else if ret == "str" {
    vec.push(lines,
             string.format("{}const char *rv = (const char *)({});",
                           [indent, call]));
    vec.push(lines, string.format("{}return nb_scalar_str(rv);", [indent]))
  } else if ret == "handle" or ret == "handle!" {
    vec.push(lines, string.format("{}void *rv = (void *)({});",
                                  [indent, call]));
    if ret == "handle!" {
      vec.push(lines,
               string.format("{}return nb_handle_require(rv, {});",
                             [indent, binding]))
    } else {
      vec.push(lines,
               string.format("{}return nb_handle_or_null(rv);", [indent]))
    }
  } else if ret == "status" {
    vec.push(lines, string.format("{}int64_t rv = (int64_t)({});",
                                  [indent, call]));
    vec.push(lines,
             string.format("{}if (rv != 0) nb_panic_status({}, rv);",
                           [indent, binding]));
    vec.push(lines, string.format("{}return nb_null();", [indent]))
  } else if ret == "bytes" {
    if buffer.kind == "" {
      diag.panic("return role bytes without buffer");
      return lines
    };
    if buffer.kind == "out_bytes" {
      ;; 长度是 C 通过 size_t* 写回的。
      vec.push(lines, string.format("{}(void)({});", [indent, call]));
      vec.push(lines,
               string.format("{}return nb_str_take({}, {});",
                             [indent, buffer.buf, buffer.extra]))
    } else {
      ;; 长度取 C 的返回值：<0 当 0，>容量按容量截断（07 §3）。
      vec.push(lines, string.format("{}int64_t rv = (int64_t)({});",
                                    [indent, call]));
      vec.push(lines, string.format("{}if (rv < 0) rv = 0;", [indent]));
      vec.push(lines,
               string.format("{}if (rv > {}) rv = {};",
                             [indent, buffer.extra, buffer.extra]));
      vec.push(lines,
               string.format("{}return nb_str_take({}, rv);",
                             [indent, buffer.buf]))
    }
  } else if ret == "none" {
    vec.push(lines, string.format("{}(void)({});", [indent, call]));
    vec.push(lines, string.format("{}return nb_null();", [indent]))
  } else {
    diag.panic(string.format("bad return role '{}'", [ret]))
  };
  lines
};

;; c_bind_field / c_bind_deref 的读角色 → return 行（stage0 _value_conversion，
;; 07 §8.2）。
let __value_conversion = lmb (let indent<str>, let expr<str>, let role<str>)<vec<str>> {
  let lines<vec<str>> = vec.new();
  if role == "int" {
    vec.push(lines,
             string.format("{}return nb_scalar_int((int64_t)({}));",
                           [indent, expr]))
  } else if role == "float" {
    vec.push(lines,
             string.format("{}return nb_scalar_float((double)({}));",
                           [indent, expr]))
  } else if role == "handle" {
    vec.push(lines,
             string.format("{}return nb_handle_or_null((void *)({}));",
                           [indent, expr]))
  } else if role == "str" {
    vec.push(lines,
             string.format("{}return nb_scalar_str((const char *)({}));",
                           [indent, expr]))
  } else {
    diag.panic(string.format("bad field role '{}'", [role]))
  };
  lines
};

;; c_bind_func 的 glue：参数转换 + 调用 + 返回转换 + 关闭类置空
;; （stage0 _bind_func_glue）。
;; 关闭类的置空行插在 return 行**之前**（conversion.insert(len-1, …)）：
;; 顺序是"先取返回值/判断，再把 handle 置空"，多个 handle 依次插在同一位置。
let __bind_func_glue = lmb (let glue_name<str>,  let node<record[k:int, line:int, col:int, symbol:str, params:arr<str>, ret:str]>)<vec<str>> {
  let info = __glue_c_args(node);
  let fixed<int> = __glue_arity(node);
  var check = "";
  if fixed < 0 {
    ;; 含 rest：下限是"非 rest 参数"个数，n 可以更大（07 §8）。
    var minimum = 0;
    var i = 0;
    while i < array.len(node.params) {
      if array.at(node.params, i) != "rest" {
        minimum = minimum + 1
      };
      i = i + 1
    };
    check = string.format("    if (n < {}) nb_panic_arity({}, n);",
                          [minimum, minimum])
  } else {
    check = string.format("    if (n != {}) nb_panic_arity({}, n);",
                          [fixed, fixed])
  };
  let c_args = vec.to_array(info.args);
  var call = "";
  if array.len(c_args) == 0 {
    call = string.format("{}()", [node.symbol])
  } else {
    call = string.format("{}({})",
                         [node.symbol, string.join(c_args, ", ")])
  };

  let body = vec.new();
  __append_vec(body, info.lines);
  let conversion = __return_conversion("    ", call, node.ret, node.symbol,
                                       info.buffer);
  let handle_list = vec.to_array(info.handles);
  if array.len(handle_list) > 0 and __is_close_like(node.symbol) == 1 {
    let conv = vec.to_array(conversion);
    var i = 0;
    while i < array.len(conv) - 1 {
      vec.push(body, array.at(conv, i));
      i = i + 1
    };
    i = 0;
    while i < array.len(handle_list) {
      let vname = array.at(handle_list, i);
      vec.push(body,
               string.format("    if ({} != NULL) {}->p = NULL;", [vname, vname]));
      i = i + 1
    };
    vec.push(body, array.at(conv, array.len(conv) - 1))
  } else {
    __append_vec(body, conversion)
  };

  let lines = vec.new();
  ;; v3.39：glue 直接就是闭包 ABI（NScope*, NbVal*, int64_t）。原来它在
  ;; nb_wrap_* 里被同名转发一次，每次调 std 原语都多一趟调用（v3.38 的
  ;; profile：nb_wrap_* 合计 8%）。env 用不上，但闭包协议要求占位。
  vec.push(lines,
           string.format("static NbVal {}(NScope *env, NbVal *av, int64_t n) {{",
                         [glue_name]));
  vec.push(lines, "    (void)env;");
  vec.push(lines, check);
  if array.len(node.params) == 0 {
    vec.push(lines, "    (void)av;")
  };
  __append_vec(lines, body);
  vec.push(lines, "}");
  lines
};

;; 字段 / 解引用 / 分配 的固定 glue 形状（stage0 _bind_op_glue，07 §8.2）。
let __bind_op_glue = lmb (let glue_name<str>,  let node<Node>)<vec<str>> {
  let arity<int> = __bind_arity(node);
  let who<str> = __bind_who(node);
  let lines<vec<str>> = vec.new();
  vec.push(lines,
           string.format("static NbVal {}(NScope *env, NbVal *av, int64_t n) {{",
                         [glue_name]));
  vec.push(lines, "    (void)env;");
  vec.push(lines,
           string.format("    if (n != {}) nb_panic_arity({}, n);",
                         [arity, arity]));
  if node.k == ast.K_BIND_ALLOC {
    ;; 裸指针 → handle，**不检查 NULL**（07 §8.1 的 nb_handle_from）。
    vec.push(lines, "    (void)av;");
    vec.push(lines,
             string.format("    return nb_handle_from(nb_arena_zero((int64_t)sizeof({})));",
                           [node.ctype]));
    vec.push(lines, "}");
    return lines
  };
  vec.push(lines,
           string.format("    NbHandle *h0 = nb_arg_handle(av[0], {});",
                         [who]));
  if node.k == ast.K_BIND_FIELD {
    let expr = string.format("(({} *)h0->p)->{}", [node.ctype, node.field]);
    __append_vec(lines, __value_conversion("    ", expr, node.role))
  } else if node.k == ast.K_BIND_DEREF {
    let expr = string.format("*({} *)h0->p", [node.ctype]);
    __append_vec(lines, __value_conversion("    ", expr, node.role))
  } else if node.k == ast.K_BIND_FIELD_SET {
    var right = "";
    if node.role == "int" {
      right = string.format("nb_arg_int(av[1], {})", [who])
    } else {
      right = string.format("nb_arg_float(av[1], {})", [who])
    };
    vec.push(lines,
             string.format("    (({} *)h0->p)->{} = {};",
                           [node.ctype, node.field, right]));
    vec.push(lines, "    return nb_null();")
  } else if node.k == ast.K_BIND_DEREF_SET {
    var right = "";
    if node.role == "int" {
      right = string.format("nb_arg_int(av[1], {})", [who])
    } else {
      right = string.format("nb_arg_float(av[1], {})", [who])
    };
    vec.push(lines, string.format("    *({} *)h0->p = {};",
                                  [node.ctype, right]));
    vec.push(lines, "    return nb_null();")
  } else {
    diag.panic("bad bind node")
  };
  vec.push(lines, "}");
  lines
};

;; 生成 glue 并追加到本模块的 glue 行（v3.39：wrap 层已删除，glue 自己就是
;; 闭包 ABI，建闭包的地方直接拿 glue 的名字）。
let __emit_glue = lmb (let out<vec<str>>,  let glue_name<str>,  let node<Node>)<vec<str>> {
  var lines<vec<str>> = vec.new();
  if node.k == ast.K_BIND_FUNC {
    lines = __bind_func_glue(glue_name, node)
  } else {
    lines = __bind_op_glue(glue_name, node)
  };
  __append_vec(out, lines);
  vec.push(out, "");
  lines
};

;; ═══════════════════════════════════════════════════════════════════════
;; 运算符表（stage0 lower.py 末尾的 _UNARY_C / _UNARY_IR / _BINARY_C /
;; _BINARY_IR / _COMPARE_C / _COMPARE_IR）
;; ═══════════════════════════════════════════════════════════════════════
;; nblang 没有 dict，改成一串 if；op 是解析器写进 AST 的原文（"-"、"<<"、
;; "not in" 等），不需要重新归一化。表里没有的 op 属于编译器不变量破坏，
;; 用 panic（正常语料不会到）。

let __unary_c = lmb (let op<str>)<str> {
  if op == "-" { return "nb_negate" };
  if op == "~" { return "nb_not_bits" };
  if op == "not" { return "nb_not" };
  diag.panic(string.format("bad unary op '{}'", [op]));
  ""
};

let __unary_ir = lmb (let op<str>)<str> {
  if op == "-" { return "negate" };
  if op == "~" { return "not_bits" };
  if op == "not" { return "not" };
  diag.panic(string.format("bad unary op '{}'", [op]));
  ""
};

let __binary_c = lmb (let op<str>)<str> {
  if op == "+" { return "nb_add" };
  if op == "-" { return "nb_sub" };
  if op == "*" { return "nb_mul" };
  if op == "/" { return "nb_div" };
  if op == "%" { return "nb_mod" };
  if op == "&" { return "nb_and" };
  if op == "|" { return "nb_or" };
  if op == "^" { return "nb_xor" };
  if op == "<<" { return "nb_shl" };
  if op == ">>" { return "nb_shr" };
  diag.panic(string.format("bad binary op '{}'", [op]));
  ""
};

let __binary_ir = lmb (let op<str>)<str> {
  if op == "+" { return "add" };
  if op == "-" { return "sub" };
  if op == "*" { return "mul" };
  if op == "/" { return "div" };
  if op == "%" { return "mod" };
  if op == "&" { return "and" };
  if op == "|" { return "or" };
  if op == "^" { return "xor" };
  if op == "<<" { return "shl" };
  if op == ">>" { return "shr" };
  diag.panic(string.format("bad binary op '{}'", [op]));
  ""
};

let __compare_c = lmb (let op<str>)<str> {
  if op == "<" { return "nb_lt" };
  if op == "<=" { return "nb_le" };
  if op == ">" { return "nb_gt" };
  if op == ">=" { return "nb_ge" };
  if op == "==" { return "nb_eq" };
  if op == "!=" { return "nb_ne" };
  if op == "is" { return "nb_is" };
  if op == "in" { return "nb_in" };
  diag.panic(string.format("bad compare op '{}'", [op]));
  ""
};

let __compare_ir = lmb (let op<str>)<str> {
  if op == "<" { return "lt" };
  if op == "<=" { return "le" };
  if op == ">" { return "gt" };
  if op == ">=" { return "ge" };
  if op == "==" { return "eq" };
  if op == "!=" { return "ne" };
  if op == "is" { return "is" };
  if op == "in" { return "in" };
  diag.panic(string.format("bad compare op '{}'", [op]));
  ""
};

;; ═══════════════════════════════════════════════════════════════════════
;; 对外入口（04 §3：lower(order) → 降级后的模块数组）
;; ═══════════════════════════════════════════════════════════════════════
;; order 是 modules.resolve 排好的模块数组（依赖在前、入口在后）。函数编号
;; 跨模块连续（09 §3）：一个模块降级完把 next_fn 传给下一个模块。
;; 每个模块的 ast 字段已由 parser.parse 填好；这里只读不写 AST。
;;
;; release = 1 时走 09 §6.1 的 release 模式：不生成 nb_set_here 插桩。默认为 0，
;; 也就是与 stage0 完全一致的 debug 产物（fixpoint 只在同一模式内比较）。
let lower = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>,  let release<int>,  let field_types<map<str,int>>,  let auto_types<map<str,arr<arr<str>>>>)<arr<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>> {
  let result<vec<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>> = vec.new();
  ;; 模块名 → 该模块 export 顺序（= 模块记录里的字段下标）。
  let export_index<map<str,arr<str>>> = map.new();
  let export_direct<map<str,map<str,str>>> = map.new();
  let export_fn<map<str,map<str,str>>> = map.new();
  let export_sym<map<str,map<str,str>>> = map.new();
  let export_specs<map<str,map<str,map<str,str>>>> = map.new();
  var next_fn = 0;
  var i = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    let st = __lowerer(info.name, info.file_id, info.exports, next_fn,
                       release, export_index, export_direct, field_types,
                       export_fn, export_sym, export_specs, auto_types);
    let module = __lower_module(st, info.ast.statements);
    ;; 入口模块是 resolve 后序的最后一项；只有 emit 的 typed export 还需要
    ;; 入口 AST。其余模块 lower 完即可释放 AST，显著降低存活对象与 GC 成本。
    if i + 1 < array.len(order) {
      info.ast = record[file: info.ast.file, statements: []]
    };
    next_fn = st.next_fn;
    vec.push(result, module);
    i = i + 1
  };
  vec.to_array(result)
};

;; mangle 也要导出：spec 09 §3 的单射变换是产物确定性的一部分，
;; tests/run.py 的 static/names 检查直接 import stage0 的 lower.mangle。
;; stage1 目前自己只在下游用，但保持同名同语义导出，方便差分脚本互相对照。
export lower, mangle;
