;; stage1/lower.mud — AST → 降级结果（spec/04-interfaces.md §3、spec/09-lowering.md）
;;
;; lower(order) 接收按依赖排好序的模块数组（每个模块的 ast 字段已由
;; parser.parse 填好），返回降级后的函数序列。每个模块降级成：
;;     record[ name: "std/core/io",
;;             init: closure,      ;; 顶层语句组成的初始化函数
;;             fns: [closure…],    ;; 模块里的闭包，按出现顺序
;;             glue: [str…] ]      ;; c_bind_* 生成的 glue 行（07 §8）
;;
;; 09 §5 决定"生成什么语句、临时变量怎么编号"，§8 只负责按固定格式写 C；
;; 这条分界是 fixpoint 能成立的前提，lower 里不许出现 C 文本拼接。
;;
;; 依赖：stage1/diag。只读 AST 的字段形状（04 §2），不回调 parser 的函数。
;;
;; 状态：骨架。lower 还没实现，走到就退出 2。

let diag = import("diag");

;; 04 §3：lower(ast/order) -> fn_list。stage1 按模块整体降级（模块间顺序已由
;; modules.resolve 排好），所以参数是模块数组而不是单个 AST。
let lower = lmb (let order) {
  diag.not_implemented("stage1 lower (lower)")
};

export lower;