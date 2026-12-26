;; stage1/emit_c.mud — 降级结果 → C 文本（spec/04-interfaces.md §3、spec/09-lowering.md §8）
;;
;; emit(order, lowered, search_paths) -> record[ text: C 源码, links: 链接库名数组 ]
;;
;; 契约（09 §8）：emit_c **只做格式化**，不做任何决定。生成什么语句、临时变量
;; 怎么编号、标签叫什么，lower 已经定完；这里只把它们按固定格式摆进 C 文件：
;;
;;   #include（标准头 + c_header 并集）
;;   → runtime 声明块（runtime/nbrt.h 原样嵌入）
;;   → 文件表 nb_file_names / nb_file_count
;;   → 模块全局 nb_mod_<mangled>
;;   → FFI glue
;;   → 闭包函数前置声明
;;   → fn_* / init_* 定义（按编号顺序）
;;   → main（启动序列）
;;
;; 输出契约（09 §8、§10，tests/run.py 的 deterministic 检查就是它）：
;;   * 4 空格缩进、只用 '\n'、不折行、函数体内不空行、顶层声明之间一个空行；
;;   * 不出现注释、版本号、时间戳、绝对路径；
;;   * 每条语句前一行 nb_set_here(f, l, c)（那是 lower 填进 lines 的，
;;     emit 只负责缩进）；
;;   * 同一份源码的产物逐字节稳定。
;;
;; ── 两个 stage1 特有的接口细节 ─────────────────────────────────────────
;; 1. `search_paths`：stage0 的 runtime_h.py 按"自己所在目录的父目录"找
;;    runtime/nbrt.h；stage1 是编译产物，没有"自己所在目录"可用，所以按
;;    模块搜索路径找：依次试 `<dir>/runtime/nbrt.h`，最后试 cwd 相对路径
;;    `runtime/nbrt.h`。`-I 仓库根`（build.py 与 tests/run.py 都这么传）
;;    因此能命中。找不到按编译器自身不完整处理（退 2，见 diag.internal_error）。
;; 2. `links`：stage0 把 c_link 并集（nbrt 在前）写成 `<输出>.libs` 的行。
;;    stage1 把同一份数组返回给 nblc，由 nblc 决定写到哪（04 §8 / 07 §1）。
;;
;; 依赖：stage1/diag、std/core/{io,string,fs,array,vec}。不 import lower：
;; C 文本的形状只由 lowered 的数据决定。

let diag   = import("diag");
let ast = import("ast");
let fs     = import("std/core/fs");
let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");
let map    = import("std/core/map");

;; ═══════════════════════════════════════════════════════════════════════
;; 小工具：字符串判定与 C 字面量
;; ═══════════════════════════════════════════════════════════════════════

;; s 是否以 prefix 开头（nblang 没有 startswith 原语）。
let __has_prefix = lmb (let s<str>, let prefix<str>)<int> {
  let m = array.len(prefix);
  if array.len(s) < m { return 0 };
  if string.slice(s, 0, m) == prefix { 1 } else { 0 }
};

;; s 去掉所有行尾换行（模拟 Python 的 rstrip("\n")：只去 "\n"，不是其余空白）。
let __rstrip_newlines = lmb (let s<str>)<str> {
  var end = array.len(s);
  while end > 0 {
    if array.at(s, end - 1) != 10 { break };
    end = end - 1
  };
  string.slice(s, 0, end)
};

;; C 字符串字面量：emit_c 专用，与 lower 的 cstr 规则不同！
;; 这里**不**特判 \n / \t，其余非可打印字节一律三位八进制（09 §8：
;; 文件名表只用它；写成 \xNN 会让后面的十六进制字符被吞进来）。
let __c_string = lmb (let data<str>)<str> {
  let parts = vec.new();
  vec.push(parts, "\"");
  var i<int> = 0;
  while i < array.len(data) {
    let b = array.at(data, i);
    if b == 34 {
      vec.push(parts, "\\\"")
    } else if b == 92 {
      vec.push(parts, "\\\\")
    } else if b >= 32 and b <= 126 {
      vec.push(parts, string.character(b))
    } else {
      vec.push(parts, string.format("\\{}", [__octal3(b)]))
    };
    i = i + 1
  };
  vec.push(parts, "\"");
  string.join(vec.to_array(parts), "")
};

;; 三位八进制（补零），Python `"\\%03o" % b` 的等价物。
let __octal3 = lmb (let value<int>)<str> {
  let d2<int> = value >> 6;
  let d1<int> = (value >> 3) & 7;
  let d0<int> = value & 7;
  string.format("{}{}{}", [d2, d1, d0])
};

;; ═══════════════════════════════════════════════════════════════════════
;; runtime/nbrt.h：定位、切分、原样嵌入
;; ═══════════════════════════════════════════════════════════════════════

;; 按模块搜索路径找 runtime/nbrt.h。顺序见文件头；找不到返回 null。
let __find_runtime_header = lmb (let search_paths<arr<str>>)<str> {
  var i<int> = 0;
  while i < array.len(search_paths) {
    let candidate<str> = string.format("{}/runtime/nbrt.h",
                                  [array.at(search_paths, i)]);
    if fs.file_exists(candidate) == 1 { return candidate };
    i = i + 1
  };
  ;; 兜底：命令是在仓库根目录执行的（stage0 也是这样能找到 runtime/）。
  if fs.file_exists("runtime/nbrt.h") == 1 { return "runtime/nbrt.h" };
  ""
};

;; 读 nbrt.h 并切成 (标准头, 声明) 两段。
;; nbrt.h 的开头是连续的 `#include <...>` 行（09 §8：先 #include，再原型），
;; 所以把开头那段单独拎出来，好让 c_header 的 include 排在它后面。
let __runtime_sections = lmb (let search_paths<arr<str>>)<record[includes:str, decls:str]> {
  let path<str> = __find_runtime_header(search_paths);
  if path == "" {
    diag.internal_error("cannot read runtime header runtime/nbrt.h")
  };
  let text<str> = fs.read_file(path);
  let lines<arr<str>> = string.split(text, "\n");
  var i<int> = 0;
  while i < array.len(lines) {
    if __has_prefix(array.at(lines, i), "#include ") == 0 { break };
    i = i + 1
  };
  if i == 0 {
    diag.internal_error(string.format(
      "{}: expected leading #include lines", [path]))
  };
  let includes<str> = string.format("{}\n", [string.join(array.slice(lines, 0, i),
                                                    "\n")]);
  let decls<str> = string.join(array.slice(lines, i, array.len(lines)), "\n");
  ;; 只有空白说明 nbrt.h 里没有声明块：编译器自身不完整。
  if array.len(__rstrip_newlines(decls)) == 0 {
    diag.internal_error(string.format("{}: no declarations after #include lines",
                                      [path]))
  };
  record[ includes: includes, decls: decls ]
};

;; ═══════════════════════════════════════════════════════════════════════
;; 函数与模块的排版
;; ═══════════════════════════════════════════════════════════════════════

;; 一个降级后的 C 函数：签名 + 局部变量声明 + 平铺语句。
;; fn_* 是闭包函数（env/argv/argc 三参），init_* 是模块初始化（无参）。
let __raw_proto = lmb (let name<str>)<str> {
  let parts<arr<str>> = string.split(name, ":");
  let rty<str> = array.at(parts, 1);
  let cname<str> = array.at(parts, 2);
  let sig_str<str> = array.at(parts, 3);
  var ret_c<str> = "NbVal";
  if rty == "1" { ret_c = "int64_t" }
  else if rty == "2" { ret_c = "double" };
  if array.len(sig_str) == 0 {
    return string.format("static {} {}(void)", [ret_c, cname])
  };
  let sigs<arr<str>> = string.split(sig_str, ",");
  let ps<vec<str>> = vec.new();
  var i<int> = 0;
  while i < array.len(sigs) {
    let s<str> = array.at(sigs, i);
    if s == "1" {
      vec.push(ps, string.format("int64_t p{}", [i]))
    } else if s == "2" {
      vec.push(ps, string.format("double p{}", [i]))
    } else {
      vec.push(ps, string.format("NbVal p{}", [i]))
    };
    i = i + 1
  };
  string.format("static {} {}({})", [ret_c, cname, string.join(vec.to_array(ps), ", ")])
};

let __emit_function = lmb (let fn<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>)<str> {
  let name = fn.name;
  let lines<vec<str>> = vec.new();
  if __has_prefix(name, "raw:") == 1 {
    vec.push(lines, string.format("{} {{", [__raw_proto(name)]))
  } else if __has_prefix(name, "fn_") == 1 {
    vec.push(lines, string.format(
      "static NbVal {}(NScope *env, NbVal *argv, int64_t argc) {{", [name]))
  } else {
    vec.push(lines, string.format("static NbVal {}(void) {{", [name]))
  };
  ;; 09 §8：局部声明在函数开口处一次性给出，顺序按编号。
  if fn.temps > 0 {
    let decls<arr<str>> = array.filled(fn.temps, "");
    var t<int> = 0;
    while t < fn.temps {
      array.set_at(decls, t, string.format("t{}", [t]));
      t = t + 1
    };
    vec.push(lines, string.format("    NbVal {};", [string.join(decls, ", ")]))
  };
  ;; 实参数组 a0, a1, …：每次调用一个新号，声明同样提到函数头。
  var a<int> = 0;
  while a < array.len(fn.argv) {
    let slot = array.at(fn.argv, a);
    vec.push(lines, string.format("    NbVal {}[{}];", [slot.name, slot.size]));
    a = a + 1
  };
  ;; 09 §2（v3.36）：槽位名/冻结位是 static const 表，栈作用域与字符串
  ;; 字面量是函数内的一次性声明；块执行时都没有运行期开销。
  var st<int> = 0;
  while st < array.len(fn.statics) {
    vec.push(lines, string.format("    {}", [array.at(fn.statics, st)]));
    st = st + 1
  };
  var d<int> = 0;
  while d < array.len(fn.decls) {
    vec.push(lines, string.format("    {}", [array.at(fn.decls, d)]));
    d = d + 1
  };
  var s<int> = 0;
  while s < array.len(fn.lines) {
    vec.push(lines, string.format("    {}", [array.at(fn.lines, s)]));
    s = s + 1
  };
  vec.push(lines, "}");
  string.join(vec.to_array(lines), "\n")
};

;; 09 §3：函数编号按降级顺序分配，定义也按编号输出。
;; lower 里嵌套闭包是"外层先拿号、函数体后降级"，所以 fns 数组的顺序
;; 未必等于编号顺序——这里必须按 id 排序（stage0 的 _sorted_fns）。
;; 函数数量很少，插入排序即可，且是稳定排序。
let __sorted_fns = lmb (let fns<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>>)<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>> {
  let out<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>> = array.slice(fns, 0, array.len(fns));
  var i<int> = 1;
  while i < array.len(out) {
    let key<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]> = array.at(out, i);
    var j<int> = i - 1;
    while j >= 0 {
      let prev<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]> = array.at(out, j);
      if prev.id <= key.id { break };
      array.set_at(out, j + 1, prev);
      j = j - 1
    };
    array.set_at(out, j + 1, key);
    i = i + 1
  };
  out
};


;; 数组中是否有字符串 s（c_link / export 检查的小工具）。
let __has_in = lmb (let items<arr<str>>, let s<str>)<int> {
  var i<int> = 0;
  while i < array.len(items) {
    if array.at(items, i) == s { return 1 };
    i = i + 1
  };
  0
};

;; ═══════════════════════════════════════════════════════════════════════
;; -ir 文本（09 §9）
;; ═══════════════════════════════════════════════════════════════════════
;; 每个函数一段：首行 `fn_<k> @<模块名>:<行>`，然后每条语句缩进 2 空格；
;; 函数段之间空一行；每个模块最后是 init_<mangled>（行号固定 1）。
;; 模块之间再空一行（generate_ir 负责最后的拼接与结尾换行）。
let __emit_ir = lmb (let module<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>, let file_name<str>)<str> {
  let out<vec<str>> = vec.new();
  let fns<arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>> = __sorted_fns(module.fns);
  var i<int> = 0;
  while i < array.len(fns) {
    let fn = array.at(fns, i);
    vec.push(out, string.format("{} @{}:{}", [fn.name, file_name, fn.line]));
    var j = 0;
    while j < array.len(fn.ir) {
      vec.push(out, string.format("  {}", [array.at(fn.ir, j)]));
      j = j + 1
    };
    vec.push(out, "");           ;; 函数段之间的空行
    i = i + 1
  };
  let init<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]> = module.init;
  vec.push(out, string.format("{} @{}:1", [init.name, file_name]));
  var k = 0;
  while k < array.len(init.ir) {
    vec.push(out, string.format("  {}", [array.at(init.ir, k)]));
    k = k + 1
  };
  string.join(vec.to_array(out), "\n")
};

;; -ir 的完整文本：模块之间空一行，末尾一个换行（09 §9）。
let generate_ir = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>, let lowered<arr<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>>)<str> {
  let parts<vec<str>> = vec.new();
  var i<int> = 0;
  while i < array.len(lowered) {
    let module = array.at(lowered, i);
    vec.push(parts, __emit_ir(module, module.name));
    i = i + 1
  };
  string.format("{}\n", [string.join(vec.to_array(parts), "\n\n")])
};

;; ═══════════════════════════════════════════════════════════════════════
;; C 文本（09 §8）
;; ═══════════════════════════════════════════════════════════════════════

;; file_id → 模块显示名，按 file_id 顺序排好（panic 时 runtime 用它查名字）。
;; file_id 由扫描期按 DFS 发现顺序分配（04 §1），所以这里只需按 id 放回。
let __file_names = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>)<arr<str>> {
  let names<arr<str>> = array.filled(array.len(order), "");
  var i<int> = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    array.set_at(names, info.file_id, info.name);
    i = i + 1
  };
  names
};

;; 链接库：nbrt 在前，然后按模块初始化顺序收集 c_link，去重保首次。
let __links = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>)<arr<str>> {
  let out = vec.new();
  vec.push(out, "nbrt");
  var i = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    var j = 0;
    while j < array.len(info.links) {
      let link = array.at(info.links, j);
      if __has_in(vec.to_array(out), link) == 0 { vec.push(out, link) };
      j = j + 1
    };
    i = i + 1
  };
  vec.to_array(out)
};

;; 入口模块的 mangled 名（09 §7 的启动序列要用它取 main）。
;; mangled 由 lower 按单射规则算好；这里不重新实现一遍替换规则。
let __entry_mangled = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>, let lowered<arr<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>>)<str> {
  let by_name = map.new();
  var i = 0;
  while i < array.len(lowered) {
    map.put(by_name, array.at(lowered, i).name, array.at(lowered, i));
    i = i + 1
  };
  var j = 0;
  while j < array.len(order) {
    let info = array.at(order, j);
    if __has_in(info.exports, "main") == 1 {
      return map.get(by_name, info.name).mangled
    };
    j = j + 1
  };
  diag.panic("no entry module");
  ""
};

;; 04 §3：emit_c.emit(...) -> C 文本（stage1 多带一个 links 让 nblc 写 .libs）。
let __typed_handle_helper = "static inline void *nbx_typed_handle(NbVal v) { return nb_arg_handle(v, \"typed handle\")->p; }";

let __typed_assigns = lmb (let call_args<vec<str>>)<str> {
  let out<vec<str>> = vec.new();
  var i<int> = 0;
  while i < vec.len(call_args) {
    vec.push(out, string.format("av[{}] = {};", [i, vec.get(call_args, i)]));
    i = i + 1
  };
  string.join(vec.to_array(out), " ")
};

let __emit_typed_export = lmb (let entry_info<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, let entry_mod<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>,
                             let lp<str>, let init_fn<str>,
                             let inited_var<str>, let name<str>, let clen<str>,
                             let init_lines<vec<str>>, let header_lines<vec<str>>)<null> {
  ;; 单类型 int/float 标注的导出 lambda：生成裸 C 标量 ABI 包装。
  var lam<Node?> = null;
  var si<int> = 0;
  let stmts<arr<Node>> = entry_info.ast.statements;
  while si < array.len(stmts) {
    let st = array.at(stmts, si);
    if st.k == ast.K_LET or st.k == ast.K_VAR {
      let sname = st.name;
      let svalue = st.value;
      if sname == name and svalue.k == ast.K_LAMBDA {
        lam = svalue
      }
    };
    si = si + 1
  };
  if lam is not null {
    if lam.k == ast.K_LAMBDA {
      let ret_types = lam.ret_types;
      if ret_types is not null {
        let rets = ret_types;
        if array.len(rets) == 1 {
          let rty = array.at(rets, 0);
          let rname = rty.name;
          let rnull = rty.nullable;
          var ok_typed<int> = 0;
          if rnull == 0 and (rname == "int" or rname == "float"
                             or rname == "str" or rname == "handle") {
            ok_typed = 1
          };
          let ptypes<vec<str>> = vec.new();
          let params = lam.params;
          var pi<int> = 0;
          while pi < array.len(params) {
            let p = array.at(params, pi);
            let ptypes_v = p.types;
            if ptypes_v is null {
              ok_typed = 0
            } else {
              let pts = ptypes_v;
              if array.len(pts) != 1 {
                ok_typed = 0
              } else {
                let pt = array.at(pts, 0);
                let pt_name = pt.name;
                let pt_null = pt.nullable;
                if pt_null != 0 or (pt_name != "int" and pt_name != "float"
                                    and pt_name != "str" and pt_name != "handle") {
                  ok_typed = 0
                } else {
                  vec.push(ptypes, pt_name)
                }
              }
            };
            pi = pi + 1
          };
      if ok_typed == 1 {
        var c_ret<str> = "int64_t";
        if rname == "float" { c_ret = "double" }
        else if rname == "str" { c_ret = "char *" }
        else if rname == "handle" { c_ret = "void *" };
        let decl_args<vec<str>> = vec.new();
        let call_args<vec<str>> = vec.new();
        pi = 0;
        while pi < vec.len(ptypes) {
          let pn = vec.get(ptypes, pi);
          if pn == "int" {
            vec.push(decl_args, string.format("int64_t a{}", [pi]));
            vec.push(call_args, string.format("nb_int(a{})", [pi]))
          } else if pn == "float" {
            vec.push(decl_args, string.format("double a{}", [pi]));
            vec.push(call_args, string.format("nb_float(a{})", [pi]))
          } else if pn == "str" {
            vec.push(decl_args, string.format("const char *a{}", [pi]));
            vec.push(call_args, string.format("nb_scalar_str(a{})", [pi]))
          } else {
            vec.push(decl_args, string.format("void *a{}", [pi]));
            vec.push(call_args, string.format("nb_handle_or_null(a{})", [pi]))
          };
          pi = pi + 1
        };
        let decl_s = string.join(vec.to_array(decl_args), ", ");
        var unbox_s<str> = "nbx_unbox_i";
        if rname == "float" { unbox_s = "nbx_unbox_f" }
        else if rname == "str" { unbox_s = "nb_str_to_cstr" }
        else if rname == "handle" { unbox_s = "nbx_typed_handle" };
        vec.push(init_lines, string.format(
          "{} {}_typed_{}({}) {{ NbVal av[{}]; NbVal r; if (!{}) {}(); {} r = nb_call(nb_field(nb_mod_{}, {}, {}), av, {}); return {}(r); }}",
          [c_ret, lp, name, decl_s,
           string.format("{}", [vec.len(ptypes)]),
           inited_var, init_fn,
           __typed_assigns(call_args),
           entry_mod.mangled, __c_string(name), clen,
           string.format("{}", [vec.len(ptypes)]), unbox_s]));
        if rname == "str" {
          vec.push(header_lines, "/* the returned string must be freed by the caller */")
        };
        vec.push(header_lines,
                 string.format("{} {}_typed_{}({});", [c_ret, lp, name, decl_s]))
          }
        }
      }
    }
  };
  null
};

let generate_c = lmb (let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>, let lowered<arr<record[name:str, mangled:str, file_id:int, init:record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int], fns:arr<record[name:str, lines:arr<str>, ir:arr<str>, temps:int, argv:arr<record[name:str, size:int]>, statics:arr<str>, decls:arr<str>, id:int, file_id:int, line:int, col:int, params:int]>, glue:arr<str>, globals:arr<str>, global_names:arr<str>]>>, let search_paths<arr<str>>, let lib_mode<int>)<record[text:str, links:arr<str>, header:str]> {
  let runtime = __runtime_sections(search_paths);
  let parts = vec.new();

  ;; 1. #include：runtime 的标准头 + 所有可达模块 c_header 的并集
  ;;    （按模块初始化顺序、模块内源码顺序，去重保首次；09 §8）。
  let include_lines = string.split(__rstrip_newlines(runtime.includes), "\n");
  let include_vec = vec.new();
  var i = 0;
  while i < array.len(include_lines) {
    vec.push(include_vec, array.at(include_lines, i));
    i = i + 1
  };
  i = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    var j = 0;
    while j < array.len(info.headers) {
      let header = array.at(info.headers, j);
      vec.push(include_vec, string.format("#include <{}>", [header]));
      j = j + 1
    };
    i = i + 1
  };
  vec.push(parts, string.join(vec.to_array(include_vec), "\n"));

  ;; 2. runtime 声明块：nbrt.h 原样嵌入（只去掉行尾换行，09 §8）。
  vec.push(parts, __rstrip_newlines(runtime.decls));

  ;; 3. 文件表：panic 的位置信息用它把 file_id 换成模块名。
  let names = __file_names(order);
  let quoted = array.filled(array.len(names), "");
  var k = 0;
  while k < array.len(names) {
    array.set_at(quoted, k, __c_string(array.at(names, k)));
    k = k + 1
  };
  var weak_prefix = "";
  if lib_mode == 1 { weak_prefix = "NB_WEAK " };
  vec.push(parts, string.format(
    "{}const char *const nb_file_names[] = {{{}}};\n{}const int64_t nb_file_count = {};",
    [weak_prefix, string.join(quoted, ", "), weak_prefix, array.len(names)]));

  ;; 4. 模块全局：每个模块一个静态 NbVal，由 init_<mangled> 赋值。
  let global_lines = array.filled(array.len(lowered), "");
  var m = 0;
  while m < array.len(lowered) {
    array.set_at(global_lines, m,
                 string.format("static NbVal nb_mod_{};",
                               [array.at(lowered, m).mangled]));
    m = m + 1
  };
  vec.push(parts, string.join(global_lines, "\n"));

  ;; 4b. 模块绑定的 C 全局变量（v3.52）：各模块顶层 let/var。
  let mg = vec.new();
  m = 0;
  while m < array.len(lowered) {
    let gl = array.at(lowered, m).globals;
    var gi = 0;
    while gi < array.len(gl) {
      vec.push(mg, array.at(gl, gi));
      gi = gi + 1
    };
    m = m + 1
  };
  if vec.len(mg) > 0 {
    vec.push(parts, string.join(vec.to_array(mg), "\n"))
  };

  ;; 5. FFI glue：按模块顺序、模块内源码顺序（lower 已经排好）。
  let glue = vec.new();
  m = 0;
  while m < array.len(lowered) {
    let module_glue = array.at(lowered, m).glue;
    var g = 0;
    while g < array.len(module_glue) {
      vec.push(glue, array.at(module_glue, g));
      g = g + 1
    };
    m = m + 1
  };
  if vec.len(glue) > 0 {
    vec.push(parts, __rstrip_newlines(string.join(vec.to_array(glue), "\n")))
  };

  ;; 6. 闭包函数前置声明：函数之间可能互相引用（递归 / 相互递归）。
  let forward = vec.new();
  m = 0;
  while m < array.len(lowered) {
    let fns = __sorted_fns(array.at(lowered, m).fns);
    var f = 0;
    while f < array.len(fns) {
      let fnm = array.at(fns, f).name;
      if __has_prefix(fnm, "raw:") == 1 {
        vec.push(forward, string.format("{};", [__raw_proto(fnm)]))
      } else {
        vec.push(forward, string.format(
          "static NbVal {}(NScope *env, NbVal *argv, int64_t argc);",
          [fnm]))
      };
      f = f + 1
    };
    m = m + 1
  };
  if vec.len(forward) > 0 {
    vec.push(parts, string.join(vec.to_array(forward), "\n"))
  };

  ;; 7. 函数定义：按模块初始化顺序，模块内按 fn 编号，最后是该模块的 init。
  m = 0;
  while m < array.len(lowered) {
    let module = array.at(lowered, m);
    let fns = __sorted_fns(module.fns);
    var f = 0;
    while f < array.len(fns) {
      vec.push(parts, __emit_function(array.at(fns, f)));
      f = f + 1
    };
    vec.push(parts, __emit_function(module.init));
    m = m + 1
  };

  ;; 8. 启动序列（09 §7）：启动 runtime → 注册 GC 全局根 → 按依赖顺序
  ;;    初始化每个模块 → 调入口模块的 main（0 个实参；元数不对是运行期 panic）。
  let roots = vec.new();
  m = 0;
  while m < array.len(lowered) {
    let mod = array.at(lowered, m);
    vec.push(roots, string.format("&nb_mod_{}", [mod.mangled]));
    let gnames = mod.global_names;
    var gi = 0;
    while gi < array.len(gnames) {
      vec.push(roots, string.format("&{}", [array.at(gnames, gi)]));
      gi = gi + 1
    };
    m = m + 1
  };
  if vec.len(roots) > 0 {
    vec.push(parts,
             string.format("static NbVal *const nbx_globals[] = {{{}}};",
                           [string.join(vec.to_array(roots), ", ")]))
  };
  var header_text = "";
  if lib_mode == 0 {
    let main_lines = vec.new();
    vec.push(main_lines, "int main(int argc, char **argv) {");
    vec.push(main_lines, "    nb_startup(argc, argv);");
    vec.push(main_lines, "    nb_gc_set_stack_base(&argc);");
    if vec.len(roots) > 0 {
      vec.push(main_lines,
               string.format("    nb_gc_add_globals(nbx_globals, {});",
                             [vec.len(roots)]))
    };
    m = 0;
    while m < array.len(lowered) {
      vec.push(main_lines, string.format("    {}();",
                                         [array.at(lowered, m).init.name]));
      m = m + 1
    };
    vec.push(main_lines, string.format(
      "    NbVal __nb_rc = nb_call(nb_field(nb_mod_{}, \"main\", 4), NULL, 0);",
      [__entry_mangled(order, lowered)]));
    vec.push(main_lines, "    return (__nb_rc.tag == NB_TAG_INT) ? (int)__nb_rc.u.i : 0;");
    vec.push(main_lines, "}");
    vec.push(parts, string.join(vec.to_array(main_lines), "\n"))
  } else {
    let entry_info = array.at(order, array.len(order) - 1);
    let entry_mod = array.at(lowered, array.len(lowered) - 1);
    let lp = string.format("nb_lib_{}", [entry_mod.mangled]);
    let init_fn = string.format("{}_init", [lp]);
    let inited_var = string.format("{}_inited", [lp]);
    let init_lines = vec.new();
    vec.push(init_lines, __typed_handle_helper);
    vec.push(init_lines, string.format("static int {} = 0;", [inited_var]));
    vec.push(init_lines, string.format("void {}(void) {{", [init_fn]));
    vec.push(init_lines, string.format("    if ({}) return;", [inited_var]));
    vec.push(init_lines, string.format("    {} = 1;", [inited_var]));
    if vec.len(roots) > 0 {
      vec.push(init_lines,
               string.format("    nb_gc_add_globals(nbx_globals, {});",
                             [vec.len(roots)]))
    };
    m = 0;
    while m < array.len(lowered) {
      vec.push(init_lines, string.format("    (void){}();",
                                         [array.at(lowered, m).init.name]));
      m = m + 1
    };
    vec.push(init_lines, "}");
    let guard = string.format("NBLANG_LIB_{}_H", [entry_mod.mangled]);
    let header_lines = vec.new();
    vec.push(header_lines, string.format("#ifndef {}", [guard]));
    vec.push(header_lines, string.format("#define {}", [guard]));
    vec.push(header_lines, "#include \"nbrt.h\"");
    vec.push(header_lines, "/* Call nb_gc_set_stack_base(&argc) after nb_startup if GC may run. */");
    vec.push(header_lines, string.format("void {}(void);", [init_fn]));
    let exports = entry_info.exports;
    var ei = 0;
    while ei < array.len(exports) {
      let name = array.at(exports, ei);
      let clen = string.format("{}", [array.len(name)]);
      vec.push(init_lines, string.format(
        "NbVal {}_get_{}(void) {{ if (!{}) {}(); return nb_field(nb_mod_{}, {}, {}); }}",
        [lp, name, inited_var, init_fn, entry_mod.mangled, __c_string(name), clen]));
      vec.push(init_lines, string.format(
        "NbVal {}_call_{}(NbVal *argv, int64_t argc) {{ if (!{}) {}(); return nb_call(nb_field(nb_mod_{}, {}, {}), argv, argc); }}",
        [lp, name, inited_var, init_fn, entry_mod.mangled, __c_string(name), clen]));
      vec.push(header_lines,
               string.format("NbVal {}_get_{}(void);", [lp, name]));
      vec.push(header_lines,
               string.format("NbVal {}_call_{}(NbVal *argv, int64_t argc);", [lp, name]));

      __emit_typed_export(entry_info, entry_mod, lp, init_fn, inited_var,
                          name, clen, init_lines, header_lines);
      ei = ei + 1
    };
    vec.push(header_lines, "#endif");
    header_text = string.format("{}\n", [string.join(vec.to_array(header_lines), "\n")]);
    vec.push(parts, string.join(vec.to_array(init_lines), "\n"))
  };

  ;; 顶层声明块之间空一行，末尾一个换行（09 §8）。
  record[ text: string.format("{}\n", [string.join(vec.to_array(parts), "\n\n")]),
          links: __links(order), header: header_text ]
};

export generate_c, generate_ir;
