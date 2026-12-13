;; stage1/emit_c.mud — 降级结果 → C 文本（spec/04-interfaces.md §3、spec/09-lowering.md §8）
;;
;; emit(order, lowered) -> C 源码字符串。emit_c 只做格式化，不做任何决定：
;; 生成什么语句、临时变量怎么编号，lower 已经定完（04 §3）。
;;
;; 输出契约（09 §8，tests/run.py 的 deterministic 检查就是它）：
;;   * 只用 '\n'，没有 CRLF；
;;   * 不出现注释、版本号、时间戳、绝对路径；
;;   * 每条语句前一行 nb_set_here(f, l, c)；同一份源码的产物逐字节稳定。
;;
;; 依赖：stage1/diag。不 import lower：C 文本的形状只由 lowered 的数据决定。
;;
;; 状态：骨架。emit 还没实现，走到就退出 2。

let diag = import("diag");

;; 04 §3：emit_c.emit(fns, mods) -> C 文本。stage1 把两者合并成
;; (order, lowered)：order 提供模块顺序与文件名，lowered 提供函数序列。
let emit = lmb (let order, let lowered) {
  diag.not_implemented("stage1 emit_c (emit)")
};

export emit;