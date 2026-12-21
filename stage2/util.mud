;; stage1/util.mud — stage1 侧的小常量（对应 stage0/util.py 的 VERSION）
;;
;; stage0 把 VERSION 放在 util.py 里，stage1 也留一个同名的薄模块，好让
;; `nblc -v` 从**一个**地方取值，而不是把版本号抄在 nblc.mud 里。
;;
;; 版本号随项目修订号更新（v3.44 → 0.3.44 …；stage0 冻结在 0.3.0 不再改）。
;; 04 §8 规定 `-v` 打印 `nblc <版本>`；stage0 与 stage1 的 -v 不再要求逐字
;; 一致（stage0 是冻结参考实现）。
let VERSION<str> = "0.4.0";

export VERSION;