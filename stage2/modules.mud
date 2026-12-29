;; stage1/modules.mud — 模块扫描、依赖排序、入口确定与跨模块校验
;; （spec/04-interfaces.md §4、§8，spec/08-modules.md）
;;
;; 这份实现逐函数对照 stage0/modules.py。两个编译器的 stderr 与 -deps
;; 的 stdout 要逐字节相同，所以下面每一处"错误顺序"、"判重键"、"报一批
;; 还是报一条"都不是随意选的，注释里写明了对应 stage0 的哪一段。
;;
;; 对外接口（stage0/nblc.py 的调用形状；stage1/nblc.mud 已按这个形状调用）：
;;
;;   scan(entry_path, include_dirs) -> graph
;;       graph = record[ modules: [module…],   ;; 先序：进入模块时追加
;;                       entry:   module|null, ;; 唯一导出 main 的那个；0/多个给 null
;;                       by_key:  map,         ;; 判重键 → module
;;                       by_name: map ]        ;; 模块名 → module
;;       搜索路径在 scan 内部构造（stage0 是 nblc.py 先调 build_search_path）：
;;       -I 目录（按给出顺序）→ 入口目录 → <入口目录>/lib → NBLANG_PATH。
;;
;;   resolve(graph) -> order
;;       依赖在前、入口在最后的后序列表。-deps 时 entry 可能是 null，所以
;;       resolve **不能**从 graph.entry 出发，而是按先序数组逐个 DFS 后序：
;;       入口是先序第一个，做完后序自然落在最后，entry 为 null 也不受影响。
;;
;;   require_entry(graph) -> module
;;       0 个导出 main → `no entry: no module exports main`；
;;       多个 → `ambiguous entry: a, b`（按模块名排序，", " 连接）。
;;       这两条是 stage0 `_determine_entry(need_entry=True)` 的报错分支，
;;       在 S1 里拆出来单独调用：-deps 走 need_entry=False 的规则，不报错。
;;
;;   validate(graph, order, entry) -> 0/1
;;       解析完成后的结构校验：import 位置、mod.name 的 name 必须导出过。
;;       stage0 是一次报完所有模块的错误再退，这里同样用 report_at 记账，
;;       最后统一 diag.finish(1)。
;;
;; module（模块摘要）记录字段：
;;     name             import 里写的名字；入口 = 清洗过的 basename（04 §1）
;;     display          诊断/-deps 显示名 —— stage0 里就是模块名，不带 .mud
;;     path             判重键：目录原样 + "/" + 名字 + ".mud"（08 §1，v3.32）
;;     file_id          文件表下标，入口 0、其余按扫描顺序递增（04 §1）
;;     exports          最后一次 export 名单（stage0 每遇一条 export 就整体覆盖）
;;     deps             依赖模块名，源码序、去重保首次
;;     tokens           lexer.tokenize 的结果
;;     ast              parser.parse 的结果（nblc 解析期填）
;;     headers/links    c_header / c_link 的字符串（去重，生成期用）
;;     top_bindings     顶层 let/var 绑定名，源码序（export 校验用）
;;     dep_locs         依赖名 → record[line, col]（第一次出现的模块名 token 位置）
;;     import_bindings  本地名 → 模块名（`let x = import("m")` 的 x）
;;     dep_infos        依赖名 → 依赖的 path 判重键（**包括别名**，resolve/validate 用 by_key 取回）
;;     alias_names      同一文件被别的名字 import 时记下来（validate 的别名表）
;;     has_export       是否见过 export（判"至多一条"）
;;
;; 依赖：stage1/lexer、stage1/diag、std/core/{array,string,vec,map,fs,io,
;;       record,type}。依赖方向（03 §5）：modules 在 lexer 之上、parser 之下。
;;
;; 实现约束（05 §一）：没有异常、没有可变字符串，所有"累积"都用 vec/map，
;; 所有"错误中止"都交给 diag（error/error_at 直接退，成批错误用
;; report_at + finish）。注意 record 字段只能赋值、不能增删，所以
;; module_info 必须一次性把全部字段建好。

let diag   = import("diag");
let ast = import("ast");
let lexer  = import("lexer");
let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");
let map    = import("std/core/map");
let fs     = import("std/core/fs");
let io     = import("std/core/io");
let rec    = import("std/core/record");

;; ── 入口模块名（04 §1，v3.30 定死的清洗规则）────────────────────────────
;; 入口模块名 = 命令行文件名的**清洗过的 basename**：
;;   1. 丢掉目录部分（`/` 与 `\` 都算分隔符）；
;;   2. 去掉 ".mud" 后缀；
;;   3. 非 `[a-zA-Z0-9_]` 的字符换成 `_`；
;;   4. 首字符是数字则前置 `_`；
;;   5. 清洗后为空则用 "entry"。
;;
;; 用 basename 是为了让绝对路径永远进不了产物与 stderr（09 §10 第 2 条）；
;; 清洗是为了让它同时是合法的 C 标识符（09 §3 的 <mangled>）。
;;
;; 例：`nblc dir/main.mud` -> main；`nblc D:/x/foo-bar.mud` -> foo_bar；
;;     `nblc ./2pass.mud` -> _2pass。
let entry_module_name = lmb (let path<str>)<str> {
  let n = array.len(path);

  ;; 1) 找最后一个路径分隔符。语言没有 rfind / replace，一个循环就够了，
  ;;    而且比"先 replace 再 split"少两次分配。
  var cut = 0;
  var i = 0;
  while i < n {
    let c = array.at(path, i);
    if c == 47 or c == 92 { cut = i + 1 };   ;; '/' 或 '\'
    i = i + 1
  };
  var name = string.slice(path, cut, n);

  ;; 2) 去掉 ".mud" 后缀（只去一次，与 stage0 的 endswith 相同）。
  let m = array.len(name);
  if m >= 4 {
    if string.slice(name, m - 4, m) == ".mud" {
      name = string.slice(name, 0, m - 4)
    }
  };

  ;; 3) 逐字节清洗：只留 ASCII 字母、数字与 `_`，其余一律换成 `_`。
  ;;    多字节 UTF-8 的每个字节都会各变一个 `_`，这是"按字节处理"的
  ;;    直接结果，与 stage0 的逐字符循环在合法 ASCII 名字上等价。
  let out<vec<str>> = vec.new();
  var j<int> = 0;
  while j < array.len(name) {
    let c = array.at(name, j);
    let keep = (c >= 48 and c <= 57) or (c >= 65 and c <= 90)
               or (c >= 97 and c <= 122) or c == 95;
    if keep {
      vec.push(out, string.character(c))
    } else {
      vec.push(out, "_")
    };
    j = j + 1
  };
  let cleaned = string.join(vec.to_array(out), "");

  ;; 4) 首字符是数字则前置 `_`；5) 空名字用 "entry"。
  if array.len(cleaned) == 0 { return "entry" };
  let first = array.at(cleaned, 0);
  if first >= 48 and first <= 57 {
    return string.format("_{}", [cleaned])
  };
  cleaned
};

;; ── 通用小工具（stage0 里是 Python 内建，S1 只能手写）──────────────────

;; 数组里有没有 x（== 逐元素；只用于 str 数组）。
let __contains = lmb (let xs<arr<str>>, let x<str>)<int> {
  var i = 0;
  var found = 0;
  while i < array.len(xs) and found == 0 {
    if array.at(xs, i) == x { found = 1 };
    i = i + 1
  };
  found
};

;; vec 里有没有 x。与 __contains 分开是因为 vec 的接口是 get/len。
let __vec_contains = lmb (let v<vec<str>>, let x<str>)<int> {
  var i = 0;
  var found = 0;
  while i < vec.len(v) and found == 0 {
    if vec.get(v, i) == x { found = 1 };
    i = i + 1
  };
  found
};

;; 不可变数组追加：grow 出新数组再写末位（语言没有 push）。
let __append = lmb (let xs<arr<str>>, let x<str>)<arr<str>> {
  let n = array.len(xs);
  let out = array.grow(xs, n + 1);
  array.set_at(out, n, x);
  out
};

;; 字符串插入排序（模块名只含 ASCII，字节序 == Python 的 str 序）。
;; stage0 的 `sorted(...)` 是稳定排序；插入排序同样稳定，结果一致。
let __sort_strings = lmb (let xs<arr<str>>)<arr<str>> {
  let n = array.len(xs);
  let a = array.grow(xs, n);           ;; 拷一份，别改调用方的数组
  var i = 1;
  while i < n {
    let x = array.at(a, i);
    var j = i;
    var done = 0;
    while j > 0 and done == 0 {
      let prev = array.at(a, j - 1);
      if prev > x {
        array.set_at(a, j, prev);
        j = j - 1
      } else {
        done = 1
      }
    };
    array.set_at(a, j, x);
    i = i + 1
  };
  a
};

;; ── token 文本比较（对应 stage0 的 _tok_text / _is）───────────────────
;; stage0 的 token.text 是 bytes；stage1 的 tok.text 是 str（词素原文）。
;; `_tok_text` 只对 IDENT/OP/PUNCT 返回原文，其余给空串 —— 这一条很关键：
;; 例如 `export "x"` 里那个 STR 不会被当成名字，报错消息里却要原样打印
;; 词素（stage0 用 tok.display()，就是原文），所以错误消息里直接用 tok.text。
let __tok_text = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<str> {
  if tok.kind == lexer.TK_IDENT or tok.kind == lexer.TK_OP or tok.kind == lexer.TK_PUNCT {
    tok.text
  } else {
    ""
  }
};

let __is = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, let text<str>)<int> {
  __tok_text(tok) == text
};

;; stage0 _scan_binding 里的局部 `at(offset, text, kind=None)`：
;; pos 越界 → 0；给了 kind 就要求 kind 相同；给了 text 就要求 _is 相同。
;; 用空串表示"这一维不检查"（词素不可能是空串，所以不存在歧义）。
let __at = lmb (let tokens<arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>>, let pos<int>, let text<str>, let kind<int>)<int> {
  if pos < 0 or pos >= array.len(tokens) { return 0 };
  let tok = array.at(tokens, pos);
  if kind >= 0 {
    if tok.kind != kind { return 0 }
  };
  if array.len(text) > 0 {
    if __is(tok, text) == 0 { return 0 }
  };
  1
};

;; ── 路径与判重键（08 §1，v3.32）────────────────────────────────────────
;; 目录 + "/" + name；目录为空（入口就在 cwd）时不留前导斜杠。
let __join_dir = lmb (let directory<str>, let name<str>)<str> {
  if array.len(directory) == 0 {
    name
  } else {
    string.format("{}/{}", [directory, name])
  }
};

;; 模块的判重键：搜索目录**原样** + "/" + 模块名 + ".mud"。
;; 不 abspath、不 normcase —— 判重就是字符串相等；stage0 同样不做规范化。
let __module_key = lmb (let directory<str>, let name<str>)<str> {
  __join_dir(directory, string.format("{}.mud", [name]))
};

;; stage0 的 os.path.dirname：取最后一个 '/' 或 '\' 之前的部分。
;; 注意不动盘符与大小写；入口路径里的 `..` 段也不折叠（模块名不允许 '.'，
;; 但入口参数是用户给的任意路径，这里只要求与 stage0 的 dirname 一致）。
;; 根目录（"/x.mud"）保留那个分隔符本身，与 ntpath.dirname 相同。
let __dirname = lmb (let path<str>)<str> {
  let n = array.len(path);
  var cut = -1;
  var i = 0;
  while i < n {
    let c = array.at(path, i);
    if c == 47 or c == 92 { cut = i };
    i = i + 1
  };
  if cut < 0 { return "" };
  if cut == 0 { return string.slice(path, 0, 1) };
  string.slice(path, 0, cut)
};

;; 模块名字符集（08 §1）：[A-Za-z0-9_] 与作为分隔的 '/'。
;; 每个段首字符必须是字母或 '_'。用 split 逐段检查比手写状态机短，
;; 而且空段（前导/尾随 '/'、连续 "//"）天然就是"非法"。
;; stage0 里是 _invalid_module_name()，返回 True 表示非法；这里返回 1 表示非法。
let __is_module_char = lmb (let c<int>)<int> {
  (c >= 48 and c <= 57) or (c >= 65 and c <= 90)
  or (c >= 97 and c <= 122) or c == 95
};

let __invalid_module_name = lmb (let name<str>)<int> {
  if array.len(name) == 0 { return 1 };
  let segments = string.split(name, "/");
  var i = 0;
  while i < array.len(segments) {
    let seg = array.at(segments, i);
    if array.len(seg) == 0 { return 1 };
    let first = array.at(seg, 0);
    if first >= 48 and first <= 57 { return 1 };
    var j = 0;
    while j < array.len(seg) {
      if __is_module_char(array.at(seg, j)) == 0 { return 1 };
      j = j + 1
    };
    i = i + 1
  };
  0
};

;; ── 搜索路径（04 §8、08 §1）────────────────────────────────────────────
;; 顺序（先命中者胜）：
;;   -I 给的目录（按出现顺序）→ 入口文件所在目录 → `<入口目录>/lib`
;;   → NBLANG_PATH 里的目录。
;;
;; 目录一律原样保留（不 abspath、不 normcase）：判重键就是"目录 + '/' +
;; 模块名 + '.mud'"拼出来的字符串，入口键是命令行参数原样。只要两边规则
;; 一致，相对 -I 与相对入口指向同一文件也不会分叉（08 §1，v3.32）。
;;
;; NBLANG_PATH 的分隔符：规范写 ':'；Windows 同时认 ';'（stage0 在
;; POSIX 上把 ';' 也先换成 ':'，在 Windows 上按 os.pathsep=';' 切）。
;; 两种都算，空段跳过 —— 与 stage0 的 `if part` 一致。
let __split_paths = lmb (let raw<str>)<arr<str>> {
  let out<vec<str>> = vec.new();
  let n<int> = array.len(raw);
  var start = 0;
  var i = 0;
  while i < n {
    let c = array.at(raw, i);
    if c == 58 or c == 59 {                 ;; ':' 或 ';'
      if i > start { vec.push(out, string.slice(raw, start, i)) };
      start = i + 1
    };
    i = i + 1
  };
  if n > start { vec.push(out, string.slice(raw, start, n)) };
  vec.to_array(out)
};

;; 编译器可执行文件所在 stage 根：<stage>/bin/nblc -> <stage>。
let compiler_root = lmb ()<str> {
  let exe = io.executable_path();
  let d = __dirname(exe);
  let n = array.len(d);
  if n >= 4 {
    let tail = string.slice(d, n - 4, n);
    if tail == "/bin" or tail == "\\bin" {
      if n == 4 { return string.slice(d, 0, 1) };
      return string.slice(d, 0, n - 4)
    }
  };
  d
};

let build_search_path = lmb (let entry_path<str>, let extra_dirs<arr<str>>)<arr<str>> {
  let entry_dir = __dirname(entry_path);
  let dirs<vec<str>> = vec.new();

  ;; 1) -I 目录，按给出顺序。
  var i = 0;
  while i < array.len(extra_dirs) {
    vec.push(dirs, array.at(extra_dirs, i));
    i = i + 1
  };

  ;; 2) 默认 stage 根（编译器可执行文件所在 stage）及其 std/。
  let croot = compiler_root();
  if array.len(croot) > 0 {
    vec.push(dirs, croot);
    vec.push(dirs, __join_dir(croot, "std"));
    let parent = __dirname(croot);
    if array.len(parent) > 0 and parent != croot {
      vec.push(dirs, parent)
    }
  };

  ;; 3) 入口目录；4) <入口目录>/lib。目录为空时 join 不留前导斜杠，
  ;;    所以入口在 cwd 时会得到 "" 与 "lib" 两项（stage0 同样如此）。
  vec.push(dirs, entry_dir);
  vec.push(dirs, __join_dir(entry_dir, "lib"));

  ;; 4) NBLANG_PATH。io.environment 不存在时给 null。
  let raw = io.environment("NBLANG_PATH");
  if raw != null {                          ;; str 与 null 的 == 是安全的
    let parts = __split_paths(raw);
    var j = 0;
    while j < array.len(parts) {
      vec.push(dirs, array.at(parts, j));
      j = j + 1
    }
  };

  ;; 去重保首次出现顺序（stage0 的 seen/result）。
  let seen = map.new();
  let out = vec.new();
  var k = 0;
  while k < vec.len(dirs) {
    let d = vec.get(dirs, k);
    if map.has(seen, d) == 0 {
      map.put(seen, d, 1);
      vec.push(out, d)
    };
    k = k + 1
  };
  vec.to_array(out)
};

;; 按搜索路径把模块名解析成文件路径（= 判重键）；找不到给 null。
;; stage0 用 os.path.isfile；这里用 fs.file_exists（"存在且可读"）。
;; 差别只在"同名目录"这种病态输入上，正常语料里两者一致。
let resolve_module = lmb (let name<str>, let search_paths<arr<str>>)<str> {
  var i<int> = 0;
  var found<str> = "";
  while i < array.len(search_paths) and found == "" {
    let candidate = __module_key(array.at(search_paths, i), name);
    if fs.file_exists(candidate) == 1 { found = candidate };
    i = i + 1
  };
  found
};

;; 构造模块摘要记录；参数顺序与文件头注释的字段顺序一致。
;; record 字段建好后不能增删，所以这里必须一次给全（包括 dep_infos 之类
;; 由 scan 后面才填的容器，先给空容器再赋值）。
let module_info = lmb (let name<str>, let display<str>, let path<str>, let file_id<int>,
                       let exports<arr<str>>, let deps<arr<str>>, let tokens<arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>>, let ast<record[file:str, statements:arr<Node>]>,
                       let headers<arr<str>>, let links<arr<str>>, let top_bindings<arr<str>>,
                       let dep_locs<map<str,record[line:int, col:int]>>, let import_bindings<map<str,str>>, let dep_infos<map<str,str>>,
                       let alias_names<arr<str>>, let has_export<int>)<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]> {
  record[ name: name, display: display, path: path, file_id: file_id,
          exports: exports, deps: deps, tokens: tokens, ast: ast,
          headers: headers, links: links, top_bindings: top_bindings,
          dep_locs: dep_locs, import_bindings: import_bindings,
          dep_infos: dep_infos, alias_names: alias_names,
          has_export: has_export ]
};

;; ── 顶层扫描（对应 stage0/modules.py 的 scan_top_level）────────────────
;; 只看括号深度 0 的 token，不解析任何表达式，只匹配四种固定形状：
;;
;;     export NAME (, NAME)* ','? ';'
;;     c_header STR ';'
;;     c_link   STR ';'
;;     let NAME = import ( STR ) ';'
;;
;; 同时记录顶层 let/var 的名字（export 校验要用）。
;;
;; 报错策略与 stage0 完全一致：**本模块内的错误一次报多条**（例如两条
;; export、export 名字不是绑定、非法模块名），用 report_at 记账，返回错误
;; 条数；调用方（scan 的 visit）看到 > 0 就 diag.finish(1)。stage0 是
;; `messages.error` 记账、scan() 里 `if messages.counts()[0]: raise`，两者
;; 的 stderr 字节序列相同（汇总行由 finish 打印）。
;;
;; 错误顺序也是 stage0 的：先按 token 顺序报扫描期错误（每条 export 的
;; 形状/重名、c 指令形状、非法模块名），扫描结束后再统一报"export 名字不是
;; 本模块顶层绑定"。顺序反了 stderr 就对不上。
let scan_top_level = lmb (let info<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>)<int> {
  let tokens = info.tokens;
  let total = array.len(tokens);
  let display = info.display;

  ;; 本模块已报的错误数；最后作为返回值。
  var errors = 0;

  ;; 带位置的 error（不退出）。stage0 的 messages.error(msg, loc)。
  let __err = lmb (let line<int>, let col<int>, let msg<str>)<null> {
    errors = errors + 1;
    diag.report_at(display, line, col, msg)
  };

  ;; 扫描状态：括号深度与"下个 token 是不是语句开始"。
  var depth = 0;
  var index = 0;
  var at_statement_start = 1;

  ;; 摘要字段的暂存容器（vec/map）；函数末尾一次性写回 info。
  var has_export = 0;
  let type_names<vec<str>> = vec.new(); ;; 顶层 type/enum 声明名（允许出现在 export）
  var export_names = vec.new();      ;; 最后一次 export 的 record[name,line,col]
  var exports = vec.new();           ;; 最后一次 export 的名字
  let deps = vec.new();              ;; 依赖名（可能含重复，末尾去重）
  let dep_locs = map.new();          ;; 依赖名 → record[line,col]（首次出现）
  let headers = vec.new();
  let links = vec.new();
  let top_bindings = vec.new();      ;; 顶层 let/var 名字，源码序
  let import_bindings = map.new();   ;; 本地名 → 模块名

  ;; 消费一条 export（对应 stage0 _scan_export）。
  ;; 注意 stage0 对每条 export 都**整体覆盖** exports / export_names_with_loc，
  ;; 所以"第二条 export"最终生效的是第二条的名字；判"至多一条"只靠
  ;; has_export。这里照抄，别自作聪明合并。
  let __scan_export = lmb (let at<int>)<null> {
    let tok = array.at(tokens, at);
    if has_export == 1 {
      __err(tok.line, tok.col, "module has more than one export statement")
    };
    has_export = 1;

    let names = vec.new();
    var cursor = at + 1;
    var expect_name = 1;
    var stop = 0;
    while stop == 0 and cursor < total and array.at(tokens, cursor).kind != lexer.TK_EOF {
      let cur = array.at(tokens, cursor);
      if __is(cur, ";") {
        stop = 1
      } else if expect_name == 1 {
        if cur.kind != lexer.TK_IDENT {
          ;; stage0 用 token.display() 打印词素原文；stage1 的 tok.text 就是原文。
          __err(cur.line, cur.col,
                string.format("expected a name in export, got '{}'", [cur.text]));
          stop = 1
        } else {
          vec.push(names, record[ name: cur.text, line: cur.line, col: cur.col ]);
          expect_name = 0;
          cursor = cursor + 1
        }
      } else if __is(cur, ",") {
        ;; 允许末尾逗号：export a, b,;
        expect_name = 1;
        cursor = cursor + 1;
        if cursor < total and __is(array.at(tokens, cursor), ";") { stop = 1 }
      } else {
        __err(cur.line, cur.col,
              string.format("expected ',' or ';' in export, got '{}'", [cur.text]));
        stop = 1
      }
    };

    if vec.len(names) == 0 {
      __err(tok.line, tok.col, "export needs at least one name")
    };

    ;; 名字列表（不含位置）——stage0 的 info.exports。
    let plain = vec.new();
    var q = 0;
    while q < vec.len(names) {
      vec.push(plain, vec.get(names, q).name);
      q = q + 1
    };
    exports = plain;
    export_names = names;

    ;; 本条 export 内部重名（stage0 在 _scan_export 末尾报，位置用 export 关键字）。
    var dup = 0;
    var a = 0;
    while a < vec.len(plain) {
      var b = a + 1;
      while b < vec.len(plain) {
        if vec.get(plain, a) == vec.get(plain, b) { dup = 1 };
        b = b + 1
      };
      a = a + 1
    };
    if dup == 1 { __err(tok.line, tok.col, "duplicate name in export") }
  };

  ;; 消费 `c_header "x";` / `c_link "x";`（对应 stage0 _scan_c_directive）。
  ;; 两条诊断都定位在指令关键字上（stage0 传的是 tok 的位置）。
  let __scan_c = lmb (let at<int>)<null> {
    let tok = array.at(tokens, at);
    let is_header = tok.text == "c_header";
    var cursor = at + 1;
    if cursor >= total or array.at(tokens, cursor).kind != lexer.TK_STR {
      __err(tok.line, tok.col,
            string.format("{} needs a string literal", [tok.text]));
      return null
    };
    let value = array.at(tokens, cursor).sval;
    cursor = cursor + 1;
    if cursor >= total or __is(array.at(tokens, cursor), ";") == 0 {
      __err(tok.line, tok.col, string.format("{} needs ';'", [tok.text]));
      return null
    };
    let target = if is_header == 1 { headers } else { links };
    ;; stage0 去重保首次（if value not in target: append）。
    if __vec_contains(target, value) == 0 { vec.push(target, value) };
    null
  };

  ;; 顶层 let/var 的绑定（对应 stage0 _scan_binding）：
  ;;   * 先记名字（即使形状不是 import 绑定，export 校验也要用）；
  ;;   * 只有 `let NAME = import ( STR )` 才记依赖。
  ;; 注意顺序：stage0 记录 top_binding 在形状匹配之前，且非法模块名只报
  ;; 一条、不把依赖记进去。
  let __scan_binding = lmb (let at<int>)<null> {
    let kind_tok = array.at(tokens, at);
    var cursor = at + 1;
    if cursor >= total or array.at(tokens, cursor).kind != lexer.TK_IDENT {
      return null                       ;; 语法错误留给解析期
    };
    let name_tok = array.at(tokens, cursor);
    let name = name_tok.text;
    if name != "_" and __vec_contains(top_bindings, name) == 0 {
      vec.push(top_bindings, name)
    };

    ;; 形状：let NAME = import ( STR ) —— 偏移相对 name_tok（cursor）。
    if kind_tok.text == "let"
       and __at(tokens, cursor + 1, "=", -1)
       and __at(tokens, cursor + 2, "import", -1)
       and __at(tokens, cursor + 3, "(", lexer.TK_PUNCT)
       and __at(tokens, cursor + 4, "", lexer.TK_STR)
       and __at(tokens, cursor + 5, ")", -1) {
      let module_tok = array.at(tokens, cursor + 4);
      let module = module_tok.sval;
      if __invalid_module_name(module) == 1 {
        __err(module_tok.line, module_tok.col,
              string.format("invalid module name: {}", [module]));
        return null
      };
      vec.push(deps, module);
      ;; dep_locs 用 setdefault：同名依赖只记第一次出现的位置。
      if map.has(dep_locs, module) == 0 {
        map.put(dep_locs, module, record[ line: module_tok.line,
                                          col: module_tok.col ])
      };
      map.put(import_bindings, name, module)
    };
    null
  };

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

  let __record_import = lmb (let name<str>, let module_tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)<null> {
    let module = module_tok.sval;
    if __vec_contains(top_bindings, name) == 0 { vec.push(top_bindings, name) };
    if __invalid_module_name(module) == 1 {
      __err(module_tok.line, module_tok.col,
            string.format("invalid module name: {}", [module]));
      return null
    };
    vec.push(deps, module);
    if map.has(dep_locs, module) == 0 {
      map.put(dep_locs, module, record[ line: module_tok.line,
                                        col: module_tok.col ])
    };
    map.put(import_bindings, name, module);
    null
  };

  ;; 形状：
  ;;   import "std/core/io";
  ;;   import wf: "std/core/flow";
  ;;   import [ "std/core/io", wf: "std/core/flow", ... ];
  let __scan_import_sugar = lmb (let at<int>)<int> {
    var p = at + 1;
    if p >= total { return at };
    let t1 = array.at(tokens, p);
    if t1.kind == lexer.TK_STR {
      __record_import(__import_alias(t1.sval), t1);
      return p
    };
    if t1.kind == lexer.TK_IDENT and __at(tokens, p + 1, ":", lexer.TK_PUNCT)
       and __at(tokens, p + 2, "", lexer.TK_STR) {
      let mt = array.at(tokens, p + 2);
      __record_import(t1.text, mt);
      return p + 2
    };
    if __is(t1, "[") == 1 {
      p = p + 1;
      while p < total {
        let cur = array.at(tokens, p);
        if cur.kind == lexer.TK_EOF { return p };
        if __is(cur, "]") == 1 { return p };
        if cur.kind == lexer.TK_STR {
          __record_import(__import_alias(cur.sval), cur);
          p = p + 1
        } else if cur.kind == lexer.TK_IDENT and __at(tokens, p + 1, ":", lexer.TK_PUNCT)
                  and __at(tokens, p + 2, "", lexer.TK_STR) {
          let mt = array.at(tokens, p + 2);
          __record_import(cur.text, mt);
          p = p + 3
        } else {
          return p
        };
        if p < total and __is(array.at(tokens, p), ",") == 1 {
          p = p + 1
        }
      };
      return p
    };
    at
  };

  ;; ── 主循环 ──────────────────────────────────────────────────────────
  ;; 深度跟踪 + 语句开始状态与 stage0 逐行对应：
  ;;   * 开括号（( [ {）进深度，离开语句开始状态；
  ;;   * 闭括号出深度（负数钳到 0）；深度回到 0 且是 `}` 时，下一 token
  ;;     是新语句开始（处理 `let f = lmb(){…}` 漏分号这种写法）；
  ;;   * 其它 token 在深度 0 且处于语句开始位置时按关键字分派；
  ;;   * 语句开始状态只在"深度 0 的 `;`"之后重置。
  ;; flow<...>[ ... ] 字面量由 parser 脱糖为隐藏绑定 __nb_flow 上的调用，
  ;; 这里记下对 std/core/flow 的隐式依赖，用户无需手动 import。
  var flow_dep = 0;
  let __looks_flow_literal = lmb (let at<int>)<int> {
    if __at(tokens, at + 1, "<", -1) == 0 { return 0 };
    var p = at + 2;
    var lv = 1;
    while p < total and lv > 0 {
      let ct = array.at(tokens, p);
      if ct.kind == lexer.TK_EOF { return 0 };
      let tx = ct.text;
      if tx == "<" { lv = lv + 1 }
      else if tx == ">" { lv = lv - 1 }
      else if tx == ">>" { lv = lv - 2 }
      else if tx == ";" or tx == "{" or tx == "}" or tx == "=" { return 0 };
      p = p + 1
    };
    if lv != 0 { return 0 };
    if p < total and __is(array.at(tokens, p), "[") == 1 { return 1 };
    0
  };

  while index < total {
    let tok = array.at(tokens, index);
    if tok.kind == lexer.TK_EOF { break };
    if flow_dep == 0 and tok.kind == lexer.TK_IDENT and tok.text == "flow"
       and __looks_flow_literal(index) == 1 {
      flow_dep = 1;
      vec.push(deps, "std/core/flow");
      if map.has(dep_locs, "std/core/flow") == 0 {
        map.put(dep_locs, "std/core/flow", record[ line: tok.line, col: tok.col ])
      };
      map.put(import_bindings, "__nb_flow", "std/core/flow")
    };

    let is_open = tok.kind == lexer.TK_PUNCT
                  and (tok.text == "(" or tok.text == "[" or tok.text == "{");
    let is_close = tok.kind == lexer.TK_PUNCT
                   and (tok.text == ")" or tok.text == "]" or tok.text == "}");
    if is_open == 1 {
      depth = depth + 1;
      at_statement_start = 0;
      index = index + 1
    } else if is_close == 1 {
      depth = depth - 1;
      if depth < 0 { depth = 0 };
      if depth == 0 and (tok.text == "}" or tok.text == "]") { at_statement_start = 1 };
      index = index + 1
    } else {
      let text = __tok_text(tok);
      if depth == 0 and at_statement_start == 1 {
        if text == "export" {
          __scan_export(index)
        } else if text == "c_header" or text == "c_link" {
          __scan_c(index)
        } else if text == "let" or text == "var" {
          __scan_binding(index)
        } else if text == "import" {
          let end_i = __scan_import_sugar(index);
          if end_i > index { index = end_i }
        } else if text == "enum" {
          if index + 1 < total and array.at(tokens, index + 1).kind == lexer.TK_IDENT {
            let tn = array.at(tokens, index + 1).text;
            if __vec_contains(type_names, tn) == 0 { vec.push(type_names, tn) }
          }
        }
      };
      at_statement_start = 0;
      if depth == 0 and __is(tok, ";") == 1 { at_statement_start = 1 };
      index = index + 1
    }
  };

  ;; 扫描结束后再校验 export 名字（08 §5.4）：必须是本模块顶层绑定。
  ;; stage0 的位置在 scan_top_level 末尾 —— 所以同一模块里"非法模块名"
  ;; 之类先报、这条后报。
  var q = 0;
  while q < vec.len(export_names) {
    let item = vec.get(export_names, q);
    if __vec_contains(top_bindings, item.name) == 0
       and __vec_contains(type_names, item.name) == 0 {
      __err(item.line, item.col,
            string.format("export name is not a top-level binding: {}",
                          [item.name]))
    };
    q = q + 1
  };

  ;; 依赖去重但保首次出现顺序：codegen 与 -deps 都依赖这个顺序。
  let unique = vec.new();
  var d = 0;
  while d < vec.len(deps) {
    let dep = vec.get(deps, d);
    if __vec_contains(unique, dep) == 0 { vec.push(unique, dep) };
    d = d + 1
  };

  ;; 写回摘要记录。
  let runtime_exports<vec<str>> = vec.new();
  var ei = 0;
  while ei < vec.len(exports) {
    let en = vec.get(exports, ei);
    if __vec_contains(type_names, en) == 0 { vec.push(runtime_exports, en) };
    ei = ei + 1
  };
  info.exports = vec.to_array(runtime_exports);
  info.deps = vec.to_array(unique);
  info.headers = vec.to_array(headers);
  info.links = vec.to_array(links);
  info.top_bindings = vec.to_array(top_bindings);
  info.dep_locs = dep_locs;
  info.import_bindings = import_bindings;
  info.has_export = has_export;

  errors
};

;; ── 扫描整个可达模块图（对应 stage0 scan）──────────────────────────────
;; 从入口文件出发做深度优先扫描。判重键不做任何路径规范化：
;;   入口键 = 命令行参数**原样**；
;;   模块键 = 搜索目录**原样** + "/" + 模块名 + ".mud"（08 §1，v3.32）。
;; 同一键只扫一次；同名不同键 → duplicate module name；用 visiting 栈检环。
;;
;; graph.modules 是**先序**（进入模块时追加），resolve 的后序正好让入口
;; 排在最后。graph.by_key 只在模块扫描**完成后**才写入：stage0 的
;; `if key in graph` 同理，否则环会先命中 "已存在" 而漏报 cycle。
let scan = lmb (let entry_path<str>, let include_dirs<arr<str>>)<record[modules:arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, entry:record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]?, by_key:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, by_name:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>]> {
  ;; 搜索路径在这里构造（stage0 是 nblc.py 调 build_search_path）。
  let search_path = build_search_path(entry_path, include_dirs);

  let by_key<map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = map.new();
  let by_name<map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = map.new();
  let modules<vec<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = vec.new();
  let visiting<vec<record[key:str, name:str]>> = vec.new();          ;; record[key,name] 栈，环检测用
  var file_id = 0;

  ;; 深度访问一个模块（对应 stage0 的内嵌 visit）。
  ;; loc_file/line/col 是**引入这个模块的那条 import 的位置**；入口没有，
  ;; 传空串 + 0 —— stage0 对入口传 import_loc=None（无位置消息）。
  let visit = lmb (let key<str>, let module_name<str>, let loc_file<str>, let loc_line<int>,
                   let loc_col<int>)<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]> {
    ;; 1) 同一键已扫完：直接复用。
    let existing = map.get(by_key, key);
    if existing is not null { return existing };

    ;; 2) 同名不同文件是编译错误（08 §1）：两个同名模块会 mangle 成同一个
    ;;    nb_mod_*，拖到链接期才炸。注意这一步在环检测**之前**，与 stage0 一致。
    let previous = map.get(by_name, module_name);
    if previous is not null and previous.path != key {
      let msg = string.format("duplicate module name: {}", [module_name]);
      if array.len(loc_file) > 0 {
        diag.error_at(loc_file, loc_line, loc_col, msg)
      } else {
        diag.error(msg)
      }
    };

    ;; 3) 环检测：visiting 里从命中位置到栈顶的名字 + 当前名字。
    var p = 0;
    while p < vec.len(visiting) {
      let stacked = vec.get(visiting, p);
      if stacked.key == key {
        let chain = vec.new();
        var q = p;
        while q < vec.len(visiting) {
          vec.push(chain, vec.get(visiting, q).name);
          q = q + 1
        };
        vec.push(chain, module_name);
        let msg = string.format("cyclic import: {}",
                               [string.join(vec.to_array(chain), " -> ")]);
        if array.len(loc_file) > 0 {
          diag.error_at(loc_file, loc_line, loc_col, msg)
        } else {
          diag.error(msg)
        }
      };
      p = p + 1
    };

    ;; 4) 建摘要并登记名字（stage0 在 tokenize 之前就 name_to_info[name]=info，
    ;;    这样递归里的同名检查能看到"正在扫描"的模块）。
    let info = module_info(module_name, module_name, key, file_id,
                           [], [], [], record[ file: "", statements: [] ],
                           [], [], [], map.new(), map.new(), map.new(), [], 0);
    file_id = file_id + 1;
    map.put(by_name, module_name, info);
    vec.push(visiting, record[ key: key, name: module_name ]);

    ;; 5) 读源文件 + 词法。stage0 _read_source 的失败消息是
    ;;    `cannot read '<模块名>': <strerror>`。语言层拿不到 errno，这里只在
    ;;    文件不可读时给出同形消息（ENOENT 是唯一现实的路径），并注释登记
    ;;    为已知差异；fs.read_file 本身失败会 panic。
    if fs.file_exists(key) == 0 {
      diag.error(string.format("cannot read '{}': No such file or directory",
                               [module_name]))
    };
    let text = fs.read_file(key);
    info.tokens = lexer.tokenize(text, info.display, info.file_id);

    ;; 6) 顶层扫描；本模块内的成批错误报完后统一 finish(1)。
    ;;    stage0 在 scan_top_level 之后立刻 `if counts: raise`，不会继续递归
    ;;    依赖 —— 所以这里也直接退，别再去扫依赖。
    let scan_errors = scan_top_level(info);
    if scan_errors > 0 { diag.finish(1) };

    ;; 7) 递归扫依赖（源码序、已去重）。注意先 resolve 路径再 visit：
    ;;    找不到就是 `module not found: <名>`，位置在 import 的模块名 token。
    var d = 0;
    while d < array.len(info.deps) {
      let dep_name = array.at(info.deps, d);
      let dep_loc_raw = map.get(info.dep_locs, dep_name);
      var dep_loc<record[line:int, col:int]> = record[ line: 0, col: 0 ];
      if dep_loc_raw is not null { dep_loc = dep_loc_raw };
      let dep_path = resolve_module(dep_name, search_path);
      if dep_path == "" {
        diag.error_at(info.display, dep_loc.line, dep_loc.col,
                      string.format("module not found: {}", [dep_name]))
      };
      let dep_info = visit(dep_path, dep_name, info.display,
                           dep_loc.line, dep_loc.col);
      map.put(info.dep_infos, dep_name, dep_path);
      ;; 别名：同一文件被不同的名字 import（entry 名与 import 名不同）。
      if dep_name != dep_info.name {
        if __contains(dep_info.alias_names, dep_name) == 0 {
          dep_info.alias_names = __append(dep_info.alias_names, dep_name)
        }
      };
      d = d + 1
    };

    ;; 8) 出栈、登记 key、按先序追加。
    vec.pop(visiting);
    map.put(by_key, key, info);
    vec.push(modules, info);
    info
  };

  ;; 入口键 = 命令行参数原样；入口名 = 清洗过的 basename（04 §1）。
  visit(entry_path, entry_module_name(entry_path), "", 0, 0);

  let mods = vec.to_array(modules);

  ;; 非报错的入口判定（stage0 _determine_entry(need_entry=False)）：
  ;; 唯一导出 main 的那个，0 个或多个都给 null。-deps 不要求 main，
  ;; 真正的入口错误留给 require_entry —— 报错时机与 stage0 一致
  ;; （入口错误在 parse 之前）。
  let candidates<vec<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = vec.new();
  var i = 0;
  while i < array.len(mods) {
    let m = array.at(mods, i);
    if __contains(m.exports, "main") == 1 { vec.push(candidates, m) };
    i = i + 1
  };
  var entry<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]?> = null;
  if vec.len(candidates) == 1 { entry = vec.get(candidates, 0) };

  record[ modules: mods, entry: entry, by_key: by_key, by_name: by_name ]
};

;; ── 依赖排序（对应 stage0 scan 里 order.append 的时机）──────────────────
;; stage0 的 order 是"从入口 DFS 的**后序**"：每个模块在它的依赖都完成后
;; 才 append，入口最后。S1 把排序独立成 resolve，但为了 -deps（entry 可能
;; 为 null）也能得到同一顺序，这里按 graph.modules 的**先序数组**逐个做
;; 后序 DFS（已访问跳过）：入口是先序第一个，后序里自然落到最后。
;;
;; 走边用 m.dep_infos（键是 import 里写的名字，包含别名），不能用
;; graph.by_name —— by_name 只按模块自己的 name 索引，别名查不到。
let resolve = lmb (let graph<record[modules:arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, entry:record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]?, by_key:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, by_name:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>]>)<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> {
  let visited = map.new();
  let out<vec<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = vec.new();

  let dfs = lmb (let m<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>)<null> {
    if map.has(visited, m.path) == 1 { return null };
    map.put(visited, m.path, 1);
    var i = 0;
    while i < array.len(m.deps) {
      let dep_name = array.at(m.deps, i);
      let dep_path = map.get(m.dep_infos, dep_name);
      let dep = map.get(graph.by_key, dep_path);
      ;; 扫描期已保证依赖可达；取不到说明图有 bug（stage0 在这里 KeyError）。
      if dep is not null {
        dfs(dep)
      } else {
        diag.panic(string.format("module {} missing from graph", [dep_name]))
      };
      i = i + 1
    };
    vec.push(out, m);
    null
  };

  let mods = graph.modules;
  var j = 0;
  while j < array.len(mods) {
    dfs(array.at(mods, j));
    j = j + 1
  };
  vec.to_array(out)
};

;; ── 入口确定（对应 stage0 _determine_entry(need_entry=True)）───────────
;; 入口 = 可达模块中唯一导出 main 的那个（01 §1、08 §2.1）。
;; 名字按字典序排序后 ", " 连接 —— stage0 是 sorted()，S1 用插入排序。
;; 注意 main 的元数不在编译期检查（08 §2.1），这里只看"导出没导出 main"。
let require_entry = lmb (let graph<record[modules:arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, entry:record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]?, by_key:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, by_name:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>]>)<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]> {
  let candidates<vec<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = vec.new();
  let mods = graph.modules;
  var i = 0;
  while i < array.len(mods) {
    let m = array.at(mods, i);
    if __contains(m.exports, "main") == 1 { vec.push(candidates, m) };
    i = i + 1
  };

  if vec.len(candidates) == 0 {
    diag.error("no entry: no module exports main")
  };
  if vec.len(candidates) > 1 {
    let names = vec.new();
    var j = 0;
    while j < vec.len(candidates) {
      vec.push(names, vec.get(candidates, j).display);
      j = j + 1
    };
    diag.error(string.format("ambiguous entry: {}",
                             [string.join(__sort_strings(vec.to_array(names)), ", ")]))
  };
  vec.get(candidates, 0)
};

;; ── 解析后的跨模块与结构校验（静态 AST 遍历）────────────────────────
;; 按 Node 枚举逐变体递归遍历，收集 Import 与 Field 节点；顺序与 stage0
;; 的 _walk（祖先先于后代、字段声明顺序）一致。
let __walk_arr = lmb (let xs<arr<Node>>, let imports<vec<Node>>, let fields<vec<Node>>)<null> {
  var i = 0;
  while i < array.len(xs) {
    __walk_node(array.at(xs, i), imports, fields);
    i = i + 1
  };
  null
};

let __walk_node = lmb (let node<Node>, let imports<vec<Node>>, let fields<vec<Node>>)<null> {
  if node.k == ast.K_IMPORT { vec.push(imports, node) }
  else if node.k == ast.K_FIELD { vec.push(fields, node) };
  if node.k == ast.K_ARRAY { __walk_arr(node.elements, imports, fields) }
  else if node.k == ast.K_ASSIGN {
    __walk_node(node.target, imports, fields);
    __walk_node(node.value, imports, fields)
  } else if node.k == ast.K_BINARY or node.k == ast.K_LOGICAL or node.k == ast.K_COMPARE {
    __walk_node(node.l, imports, fields);
    __walk_node(node.r, imports, fields)
  } else if node.k == ast.K_BLOCK { __walk_arr(node.body, imports, fields) }
  else if node.k == ast.K_CALL {
    __walk_node(node.callee, imports, fields);
    __walk_arr(node.args, imports, fields)
  } else if node.k == ast.K_CAST { __walk_node(node.value, imports, fields) }
  else if node.k == ast.K_EXPR_STMT { __walk_node(node.expr, imports, fields) }
  else if node.k == ast.K_FIELD { __walk_node(node.recv, imports, fields) }
  else if node.k == ast.K_FOR {
    __walk_node(node.iter, imports, fields);
    __walk_arr(node.body.body, imports, fields)
  } else if node.k == ast.K_IF {
    __walk_node(node.cond, imports, fields);
    __walk_arr(node.then.body, imports, fields);
    let els = node.els;
    if els is not null { __walk_node(els, imports, fields) }
  } else if node.k == ast.K_INDEX {
    __walk_node(node.recv, imports, fields);
    __walk_node(node.index, imports, fields)
  } else if node.k == ast.K_LAMBDA { __walk_arr(node.body.body, imports, fields) }
  else if node.k == ast.K_LET or node.k == ast.K_VAR {
    __walk_node(node.value, imports, fields)
  } else if node.k == ast.K_MATCH {
    __walk_node(node.subject, imports, fields);
    let arms = node.arms;
    var i = 0;
    while i < array.len(arms) {
      let arm = array.at(arms, i);
      __walk_node(arm.pattern, imports, fields);
      let guard = arm.guard;
      if guard is not null { __walk_node(guard, imports, fields) };
      __walk_node(arm.body, imports, fields);
      i = i + 1
    }
  } else if node.k == ast.K_RECORD {
    let rfs = node.fields;
    var i = 0;
    while i < array.len(rfs) {
      __walk_node(array.at(rfs, i).value, imports, fields);
      i = i + 1
    }
  } else if node.k == ast.K_RETURN {
    let value = node.value;
    if value is not null { __walk_node(value, imports, fields) }
  } else if node.k == ast.K_UNARY { __walk_node(node.x, imports, fields) }
  else if node.k == ast.K_WHILE {
    __walk_node(node.cond, imports, fields);
    __walk_arr(node.body.body, imports, fields)
  };
  null
};

let validate_module = lmb (let info<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, let name_to_info<map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>)<int> {
  var errors = 0;
  let fields = vec.new();
  let stmts = info.ast.statements;
  var i = 0;
  while i < array.len(stmts) {
    let stmt = array.at(stmts, i);
    if stmt.k == ast.K_LET or stmt.k == ast.K_VAR {
      let value = stmt.value;
      if value.k == ast.K_IMPORT {
        if stmt.k == ast.K_VAR {
          errors = errors + 1;
          diag.report_at(info.display, stmt.line, stmt.col,
                         "import is only allowed in a top-level 'let'")
        }
      } else {
        let imports = vec.new();
        __walk_node(value, imports, fields);
        var j = 0;
        while j < vec.len(imports) {
          let node = vec.get(imports, j);
          errors = errors + 1;
          diag.report_at(info.display, node.line, node.col,
                         "import must be the whole initializer of a top-level let");
          j = j + 1
        }
      }
    } else {
      let imports = vec.new();
      __walk_node(stmt, imports, fields);
      var j = 0;
      while j < vec.len(imports) {
        let node = vec.get(imports, j);
        errors = errors + 1;
        diag.report_at(info.display, node.line, node.col,
                       "import is only allowed in a top-level 'let'");
        j = j + 1
      }
    };
    i = i + 1
  };
  var j = 0;
  while j < vec.len(fields) {
    let node = vec.get(fields, j);
    if node.k == ast.K_FIELD {
      let recv = node.recv;
      if recv.k == ast.K_SYM {
        let local = recv.name;
        let module_name = map.get(info.import_bindings, local);
        if module_name != null {
          let target = map.get(name_to_info, module_name);
          if target is null {
            diag.panic(string.format("module {} missing from graph", [module_name]))
          };
          let field_name = node.name;
          if __contains(target.exports, field_name) == 0 {
            errors = errors + 1;
            diag.report_at(info.display, node.line, node.col,
                           string.format("module '{}' has no export: {}",
                                         [module_name, field_name]))
          }
        }
      }
    };
    j = j + 1
  };
  errors
};

;; 解析后的总校验。stage0 的 validate 不中止：它把**所有**模块的
;; _validate_imports 与 _validate_cross_module 都跑完，错误全打印，然后
;; nblc 看计数退 1。S1 因此在这里统计错误数，最后统一 diag.finish(1)。
;;
;; name_to_info 的构造也照抄 stage0：
;;   1) 先放每个模块自己的名字；
;;   2) 再把各模块 dep_infos 里的**别名**放进去（setdefault，不覆盖）。
;; 这样 `mod.name` 里 mod 是别名时也能找到目标模块的导出表。
let validate = lmb (let graph<record[modules:arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, entry:record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]?, by_key:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, by_name:map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>]>, let order<arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>>, let entry<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>)<int>{
  let name_to_info<map<str,record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>> = map.new();

  var i = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    map.put(name_to_info, info.name, info);
    i = i + 1
  };

  i = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    let aliases = map.keys(info.dep_infos);
    var j = 0;
    while j < array.len(aliases) {
      let alias = array.at(aliases, j);
      if map.has(name_to_info, alias) == 0 {
        let dep_path = map.get(info.dep_infos, alias);
        let dep_mod = map.get(graph.by_key, dep_path);
        if dep_mod is not null {
          map.put(name_to_info, alias, dep_mod)
        }
      };
      j = j + 1
    };
    i = i + 1
  };

  var errors = 0;
  i = 0;
  while i < array.len(order) {
    let info = array.at(order, i);
    ;; 顺序与 stage0 相同：先 import 位置，再跨模块字段（单遍遍历完成）。
    errors = errors + validate_module(info, name_to_info);
    i = i + 1
  };

  if errors > 0 { diag.finish(1) };
  ;; 无错误时返回 1，方便调用方/测试判断；stage0 的返回值同样被 nblc 忽略。
  1
};

;; 导出面 = nblc / emit_c 实际调用的接口（04 §3、§4；03 §5 的模块边界）：
;;   entry_module_name  -tokens/-ast 的显示名与入口名（04 §1）
;;   build_search_path  emit_c 找 runtime/nbrt.h 也要用同一套搜索顺序
;;   module_info        nblc 不直接调，但作为"模块记录形状"的唯一说明处导出
;;   scan / resolve / require_entry / validate  前端流水线（04 §3）
;; 其余 __ 前缀与 scan_top_level / validate_* 都是内部实现，不导出 ——
;; export 的名字必须是本模块顶层绑定，且对外接口越少越好。
export entry_module_name, build_search_path, compiler_root, module_info,
       scan, resolve, require_entry, validate;