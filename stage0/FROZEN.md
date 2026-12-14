# stage0 已冻结（v3.36-genesis）

这个目录是 **nblang 的 Python 参考实现**，冻结于 tag `v3.36-genesis`。

- 仍然可以运行：`python stage0/nblc.py file.mud -I . -o out.c`
- 仍然是语义参考：回答"某条规则当初是怎么实现的"用它，比翻历史 commit 快
- **不再接受新功能、不再接受"顺手修一下"**

## 为什么冻结

自举链的两级实现如果都在演进，每一处降级改动都要写两遍（Python 一遍、nblang
一遍），而且两份实现的对拍会一直绿——这层"红利"在加上第一个 stage0 不认识
的新语法时就会变成纯成本：stage0 编不动新的 stage1 源码，`compare.py` 与
`bootstrap.py` 的 B0 步骤一起断。

`spec/06-roadmap.md` §0.3 早就写了这条：**不并行维护两个实现；允许保留一条
诊断旁路（只读、不再演进）**。stage0 就是那条旁路。

## 冻结之后

链子变成 `stage0(仅用于重建锚点) -> old nblc -> mainline stage1 -> 自举`，
判据从"和 Python 版逐字节一致"换成"和上一版 mainline 逐字节一致"（fixpoint）
加上 `tests/golden` 的产物形状 diff。完整流程、两步走规则、以及"stage0 有 bug
怎么办"都写在 [`../docs/bootstrap.md`](../docs/bootstrap.md)。

## 唯一允许的场景

`stage0/` 里只接受两类改动：

1. 让它在**新机器/新 Python 版本**上还能跑起来（纯兼容性，产物不变）；
2. 修文档/注释里的笔误。

其余一律在 `stage1/` 里做。需要改语义时，把锚点换成一个新的 tag，而不是改这个
目录。
