;; stage1/util.mud — stage1 侧的小常量（对应 stage0/util.py 的 VERSION）
;;
;; stage0 把 VERSION 放在 util.py 里，stage1 也留一个同名的薄模块，好让
;; `nblc -v` 从**一个**地方取值，而不是把版本号抄在 nblc.mud 里。
;;
;; 版本号必须与 stage0/util.py 的 VERSION 完全一致：04 §8 规定 `-v` 打印
;; `nblc <版本>`，两个实现的 stdout 要逐字节相同。stage0 升版本时这里跟着改。
let VERSION = "0.3.0";

export VERSION;