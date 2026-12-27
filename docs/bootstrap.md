# 自举链与 stage0 冻结

**冻结生效于 `v3.36-genesis`。** 这份文档说明：从这一刻起，谁可以改、链子怎么
搭、日常怎么验证、以及为什么这样切。

## 1. 三种改动，三条路

| 你在改什么 | 碰 stage0 吗 | 怎么验证 |
|---|---|---|
| `runtime/*.c`、`std/**/*.mud`（用现有语法写） | **不碰** | `tests/run.py --nblc build/mainline/nblc`（跑被测编译器）+ `tests/perf.py` |
| 词法 / 语法 / 降级 / C 产物形状 | **不碰**（stage0 已冻结） | `tests/golden` 的 diff + `tests/ir` 快照 + `compare.py --ref <上一版>` |
| 修 stage0 自己的 bug | **不许**（见 §6） | —— |

关键区分：**标准库和 runtime 不是自举瓶颈**。它们是"被编译的源码"，任何编译器
都能编；只有**编译器自己**（`stage1/*.mud`）的源码受链子约束。

## 2. 当前 v4 自举链

当前主线是 stage2（v4 新语法编译器），stage0/stage1b 只作为历史锚点与引导：

```
stage1b/seed/nblc.c  ──cc(+ runtime)──►  stage1b/bin/nblc（引导编译器）
                                                │
                                                │ 编译 stage2/nblc.mud
                                                ▼
                                           stage2 B0
                                                │
                                                │ 编译 stage2/nblc.mud
                                                ▼
                                           stage2 B1
                                                │
                                                │ 编译 stage2/nblc.mud
                                                ▼
                                           stage2 B2（fixpoint 自检）
```

- `bootstrap.py` 只负责构建链：默认从 `stage1b/seed/nblc.c` 重建引导编译器，
  再编译 `stage2/nblc.mud`，产出 `build/bootstrap/nblc`；
- fixpoint、形状对比、回归测试与静态检查统一放在 `tests/` 下；
- 旧 stage0 → stage1 链只在历史文档/旧回归中保留，不再是日常主线。

命令：

```sh
python3 bootstrap.py                          # stage1b -> stage2 -> 校验 fixpoint
python3 bootstrap.py --rebuild-seed           # 强制从 stage1b/seed/nblc.c 重建引导编译器
python3 bootstrap.py --from stage1b/bin/nblc  # 指定引导编译器
python3 bootstrap.py --update-seed            # fixpoint 通过后写回 seed 并重建 stage1b
python3 bootstrap.py --bench                  # 附带自编译计时对比

# 编译普通程序时 build.py 默认优先 build/bootstrap/nblc（可用 --nblc 覆盖）
python3 build.py examples/hello.mud --run
python3 build.py examples/hello.mud --nblc stage1b/bin/nblc --run

# 回归验证（放在 tests/ 下）
python3 tests/v4/run.py stage2/bin/nblc1.exe
python3 tests/run.py --nblc stage2/bin/nblc1.exe
```

旧 stage0 → stage1 自举（历史链）：

```sh
python bootstrap.py --from stage0/nblc.py -o build/old/nblc
python stage1/tests/compare.py --ref build/old/nblc --build-with build/old/nblc
python tests/run.py --nblc build/mainline/nblc
```

`bootstrap.py --from` 的种子是 `.py` 时按 stage0 处理（它不认识 `--release`），
是产物时整条链都用 `--release`。两条链的 fixpoint 判据相同：**相邻两轮的 C 文本
逐字节相同**。

## 3. 两个不变量

1. **fixpoint**（唯一硬判据）：`mainline(X)` 与 `mainline(X)` 的产物逐字节相同，
   也就是说编译器对自己是幂等的。任何"这次编出来跟上次不一样"的状态都不许留。
2. **形状可见**：`tests/golden/*.c` 是整份生成的 C 的全文快照。改动 codegen 时
   diff 必须能一眼看懂；看不懂的 diff 意味着你在没意识的情况下改了契约。

stage0 冻结后，`compare.py` 的参考端从 stage0 换成 **上一版 mainline**
（`--ref`），于是"逐字节"这条判据从"和 Python 版一致"变成"和上一版一致"。这
正是我们想要的：**跨版本的变化必须显式**，而不是被一个永远跟不上新语法的参考
实现挡住。

## 3.5 形状快照（-ir / golden）只跟当前编译器

`tests/run.py` 的 `-ir` 与 `tests/golden` 是**产物形状**快照。stage0 冻结之后，
它的产物形状不再演进，拿它跑这两类快照只会报"和今天不一样"——那不是回归。
所以 `run.py` 默认（也就是测 stage0 时）把它们跳过，只有显式 `--nblc` 时才跑：

```sh
python tests/run.py                      # 行为回归（136 项），跳过 2 项形状快照
python tests/run.py --nblc build/mainline/nblc   # 全量 140 项
```

形状变化时用当前编译器重新生成快照，**逐行 review diff**：

```sh
python tests/run.py --nblc build/mainline/nblc --update -k golden
python tests/run.py --nblc build/mainline/nblc --update -k basic   # -ir 快照
```

## 4. 自举拖累（self-hosting drag）与两步走

编译器自己的源码不能用"链上还没人能编译"的语法。所以**每个语言特性分两步**：

1. **能编译**：把特性做进 mainline，用 old nblc 编它（编译器源码**先不用**这个
   特性）。跑全量测试 → 这个 mainline 成为新的 `old`。
2. **开始用**：之后才允许 `stage1/*.mud` 或 `std/**/*.mud` 使用这个特性。

违反这条的后果是得到一个"源码编不出来的二进制"——自举项目最常见的死法。检验
方法很土但有效：把 `build/old/nblc` 删掉、只按 §2 的第 2 步重跑一遍。

标准库同理：新特性一进 `std/`，所有 old 编译器就编不了 std 了，链子立刻断。

## 5. 冻结的是什么

- `stage0/`：只读。它是 `v3.36-genesis` 的语义参考实现，用来**重建锚点**、
  以及回答"这条规则当初是怎么实现的"。
- `spec/00`–`10`：仍然有效，但**描述的是 v3.36 的语言**。新增语言特性要同步改
  规范并升版本（`spec/changelog.md` 的做法），规范本身不是"冻结"的，冻结的是
  实现。
- 测试：`tests/` 里的 `.out/.err/.status/.tokens/.ast/.deps/.ir/.c` 快照全部
  可更新，但**迁移到 mainline 之后要用 `--nblc` 重新确认一遍**，避免把 AI 生成
  的期望值当成事实。

## 6. 例外：stage0 有 bug 怎么办

不改。三个理由：

1. 改了就不再是锚点——同一个 tag 重建不出同一个编译器。
2. 它是"参考语义"而不是"正确语义"：真正的语义以 `spec/` + `tests/` 为准。
3. 如果 bug 影响可观察行为，就在 mainline 里修，并在
   `README.md` 的「已知偏差」里记一条"stage0 在 X 上与规范不符"。

唯一可以改 stage0 的场景：**它连 stage1 源码都编不出来了**（例如某个语法在
mainline 里已经强制要求）。那时也不是改 stage0，而是把锚点换成一个新的 tag。

## 7. 待办

- CI：链定型后一次性加（矩阵 = `{gcc, clang} × {Linux, macOS}` 跑
  `tests/run.py --nblc`、`compare.py --ref`、`bootstrap.py --from`、`tests/perf.py`）。
- ✅ 锚点归档（已落地）：`vendor/genesis/nblc.c.gz` + `MANIFEST` 是"只用 C 编译器
  就能重建"的种子。`python tools/anchor.py seal|build|verify|chain`：
  `build` 解压种子并 cc 出来，`verify` 校验种子没漂移，`chain` 直接从种子
  自举到 mainline 并验 fixpoint（全程不碰 Python、不碰 stage0）。

**每个发版都要做的三件事**（codegen 一变，种子就得跟着走）：

```sh
python bootstrap.py --from build/old/nblc -o build/mainline/nblc   # 编出新编译器
python tests/run.py --nblc build/mainline/nblc                     # 140 项行为回归
python tools/anchor.py --nblc build/mainline/nblc seal             # 重新封存种子
python tools/anchor.py chain                                       # 种子 -> mainline -> fixpoint
cp build/mainline/nblc.exe build/old/nblc.exe                      # 提升为"上一版"
```

种子的语义是**"能编出当前源码、且编出来的东西自己幂等"**，不是"产物与种子一致"：
stage0/stage1 冻结之后 codegen 会持续演进（v3.38 → v3.39 就删了 std 的 wrap 层、
改了槽位访问的取法），所以 `bootstrap.py` 的"模式无关性"检查也从"与种子产物比"
改成了"同一份编译器 C 的 release / 默认两种构建比"。

## 4.x 多线程拆分编译（v3.53）

nblc 的产出仍然是一份 C 文本（`-o`、golden、compare 与 fixpoint 都不变），
但 `build.py` / `bootstrap.py` / `tests/run.py` / `tools/anchor.py` 在调 gcc 前
会用 `tools/split_c.py` 把这份 C 拆成多个编译单元并行编译：

- `split.h`：includes + 内嵌 `nbrt.h`；glue（`nb_c_*` / stage0 的 `nb_wrap_*`）
  以 `static inline` 放头文件，跨模块调用仍可内联；
- `globals.c`：模块全局 `nb_mod_*` / `nbx_g_*`（外部链接）；
- `part_NNN.c`：`fn_*` / `init_*` 按函数体大小均衡分桶；
- `main.c`：文件表与 `main`。

默认并行度 16（`NB_JOBS` / `--jobs` 可调）。生成的单一 C 本身没有改变；
这套拆分只是构建加速。实测 stage1 生成的 1.4 MB C 从 gcc 18.3 s 降到约
2.1 s，且拆成小 TU 后 nblc 二进制自编译从 0.13 s 进一步到 0.10 s。
