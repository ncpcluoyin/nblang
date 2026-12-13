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
;; 依赖：stage1/diag、stage1/lexer。没有单独的 ast.mud：节点形状就是 04 §2
;; 的两张表，等 parser 落地时一起写构造函数，避免先发明一层中间表示。
;;
;; 状态：骨架。parse 与 format_ast 都还没实现，走到就退出 2。

let diag  = import("diag");
let lexer = import("lexer");

;; 04 §3：parser.parse(tokens, filename) -> 单个模块的 AST。
let parse = lmb (let tokens, let file) {
  diag.not_implemented("stage1 parser (parse)")
};

;; 04 §5：-ast 的紧凑形式。
let format_ast = lmb (let module_ast) {
  diag.not_implemented("stage1 parser (format_ast)")
};

export parse, format_ast;