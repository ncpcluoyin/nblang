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
;; 依赖：stage1/lexer、stage1/diag。依赖方向见 03 §5：modules 在 parser 之下。
;;
;; 状态：骨架。scan 与 resolve 都还没实现，走到就退出 2。

let diag  = import("diag");
let lexer = import("lexer");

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

export module_info, scan, resolve;