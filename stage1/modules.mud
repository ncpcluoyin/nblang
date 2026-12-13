;; stage1/modules.mud — 模块扫描与依赖排序（spec/04-interfaces.md §4、spec/08-modules.md）
;;
;; 两个入口：
;;   scan(entry, include_dirs) -> graph
;;       graph = record[ modules: [module…], entry: module|null ]
;;       从入口文件出发按 `let x = import("m");` 深度优先遍历；同一模块只扫
;;       一次（用解析出的路径字符串判重），成环报错。每个模块只扫顶层：拿
;;       export 名字、import 名字、c_header / c_link，并完成导出校验与入口
;;       唯一性判定（08 §5 第 1–5 条）。
;;   resolve(graph) -> order
;;       order 是按依赖排好的模块数组：依赖在前、入口在后（08 §6）。-deps 不
;;       需要 main，这时 graph.entry 为 null，order 仍是全部可达模块。
;;
;; module（模块摘要；record 字段都要在 scan 里一次性建好，之后只能赋值）：
;;     record[ name: "std/core/io",          ;; import 里写的名字
;;             display: "std/core/io.mud",   ;; 报错与 -deps 打印的名字
;;             path: "…/std/core/io.mud",    ;; 判重用的路径。模块名不含
;;                                           ;; "."/".."，不需要规范化（08 §1）
;;             file_id: 1,                   ;; 文件表下标，0 = 入口
;;             exports: [],                  ;; 顶层 export 的名字
;;             deps: [],                     ;; 依赖模块名，按 import 出现顺序
;;             tokens: [],                   ;; scan 时 tokenize 的结果
;;             ast: null ]                   ;; parser.parse 的结果
;;
;; 搜索路径顺序（04 §8）：-I 给的目录 → 入口文件所在目录 → `<入口目录>/lib`
;; → NBLANG_PATH（':' 分隔，Windows 同时认 ';'）。先命中者胜。stage0 的对应
;; 实现是 stage0/modules.py 的 build_search_path() / scan() / validate()，S1
;; 要逐条对齐（包括 `ambiguous entry`、`no entry` 这些消息文本）。
;;
;; 依赖：stage1/lexer、stage1/diag、std/core/{string,array,vec}。依赖方向见
;; 03 §5：modules 在 parser 之下。
;;
;; 状态：`entry_module_name` 已实现（-tokens / -ast 的显示名要用它）；
;; scan 与 resolve 仍是骨架，走到就退出 2。

let diag   = import("diag");
let lexer  = import("lexer");
let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");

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
let entry_module_name = lmb (let path) {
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
  let out = vec.new();
  var j = 0;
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

;; 构造模块摘要记录；参数顺序与上面注释的字段顺序一致。
;; scan 真正实现前，这个函数是模块记录形状的唯一说明处。
let module_info = lmb (let name, let display, let path, let file_id,
                       let exports, let deps, let tokens, let ast) {
  record[ name: name, display: display, path: path, file_id: file_id,
          exports: exports, deps: deps, tokens: tokens, ast: ast ]
};

;; 04 §3：modules.scan(entry, search_path) -> 模块摘要图。
let scan = lmb (let entry, let include_dirs) {
  diag.not_implemented("stage1 modules (scan)")
};

;; 04 §3：linker.resolve(graph, entry) -> 依赖顺序。stage1 没有单独的
;; linker 模块（03 §11 的布局），排序放在这里。
let resolve = lmb (let graph) {
  diag.not_implemented("stage1 modules (resolve)")
};

export entry_module_name, module_info, scan, resolve;