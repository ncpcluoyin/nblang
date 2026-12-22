# 性能方案（v3.37 之后的工作重心）

测量平台：Windows 11 + MSYS2 gcc 16.2 / Python 3.14.10（和 Android 那组数字不能
直接比，但**结论一致**：钱花在"每个变量访问一次函数调用"上）。

## 1. 现状

| 指标 | 数值 |
|---|---|
| `stage1` 自编译自己（release） | **0.598 s** |
| `stage0`（CPython）同输入 | **0.400 s** |
| 比值 | stage1 是 stage0 的 **1.50×**（还比 Python 慢） |
| 产物形状 | 与上一版逐字节相同（`compare.py --ref` 1014 项 OK） |

`-O3` 0.556 s、`-O2 -flto` 0.584 s —— **编译挡位是死路**，和 v3.36 的结论一样。

### 采样（`tools/prof.py --mode winsample`，1067 个样本）

| 类别 | 明细 | 占比 |
|---|---|---|
| 槽位读写 | `nb_slot_set` 8.0 + `nb_slot_get` 6.6/3.0 + `nbx_scope_at` 2.8（+ 被内联进 `fn_*` 的部分没单列） | **≥20 %** |
| 调用机制 | `nb_call` 7.4 + std wrapper（`nb_wrap_*` 3.2+2.7+…） | **≥15 %** |
| 字段访问 | `nb_field_c` 6.8 + `nbx_key_eq` 4.7（**没内联，独立调用**） | **11.5 %** |
| 算术/比较 | `nb_eq` 2.8 + `nb_lt` 2.2 + `nb_add` | ~7 % |
| 生成函数本体 | `fn_*` 各 2~5 % | ~30 % |

### 调用次数（`--mode trace`，精确计数，一次自编译）

| 操作 | 次数 |
|---|---|
| `nb_slot_get` | **129 370 100** |
| `nbx_scope_at` / `nbx_slot_index` | 166 659 066 |
| `nb_int` | 90 487 120 |
| `nb_slot_set` | 37 288 966 |
| `nb_call` | 30 247 249 |
| `nb_field_c` | 27 217 256 |
| `nb_eq` | 13 906 665 |

129 M 次读槽 + 37 M 次写槽 / 0.6 秒 = **每秒 2.8 亿次槽位访问**。这就是全部问题的
形状：nblang 里**每个变量引用都是一次槽位访问**，而每次访问都要沿 `parent` 链走
`depth` 步、再检查下标、再检查 frozen/未初始化。

### 单点成本（microbench，本机）

| 操作 | 现在（4 轮取最优） | 理想 |
|---|---|---|
| `nb_slot_get` depth 1 / 3 / 6 | 0.46 / 0.60 / **2.41** ns | 0.22 ns（裸数组读） |
| `nb_slot_set` depth 6 | **2.37** ns | 0.22 ns |
| `nb_field_c` 命中（6 字段） | 0.87 ns | —— |
| `nb_eq(int,int)` / `nb_add` | 0.22 ns（已内联，不贵） | —— |

depth 越深越贵，而编译器自己的作用域链经常有 5~10 层（解析器、emitter 的嵌套
块）；`nb_slot_get` 在不同轮次会在 0.5~1.5 ns 之间跳（内联/constprop 的运气），
但 depth 6 稳定在 2.4 ns 上下。

按次数×成本估：129 M × ~1.5 ns + 37 M × ~2.4 ns ≈ **190 + 90 = 280 ms / 598 ms
≈ 47 %**。（采样里只看到 20 %，因为内联进 `fn_*` 的那部分记在调用者头上。）
扁帧把这两项都降到 ~0.3 ns，理论上还剩一个 250 ms 左右的口袋。

## 2. 方案

按"收益 ÷ 成本"排序。A 是唯一的数量级动作，B/C/E 是确定的小刀子，D 与 A 重叠。

### A. 扁帧：一个函数调用一个槽位数组（预估 −20 ~ −30 %）

**机制**：放弃"块 = NScope 链"的模型，改成"函数调用 = 一个 `NbVal *frame`"：

```c
/* 现在 */
cur = nb_scope_stack(&nbx_sc_0, save0, nbx_sl_0, 2, nbx_nm_0, nbx_fr_0);
nb_slot_get(cur, 1, 0)          /* 沿 parent 走 1 步，查 idx，查 UNINIT */

/* 目标 */
NbVal frame[7];                 /* 本函数所有块的所有槽，编译期算好偏移 */
frame[3]                        /* 一次 load，没有链、没有 NScope 对象 */
```

- 槽位在编译期就是绝对偏移（`0..nslots-1`），块只影响**可见性**，不影响地址；
- 块不再建作用域：`nb_scope_stack` / `nb_scope_new` / `NScope` 全部消失；
- 帧逃逸（函数体内出现 `lmb`）才把 frame 放 arena，否则放 C 栈（沿用现在的
  `st.lambdas` 计数器判定）；
- `frozen` / `uninitialized`：frozen 表静态化，按调用点选"检查版 / 免检版"；
  `uninitialized` 只对"语法上可能读前未写"的槽保留检查（同块前向引用）。

**为什么能省 20~30 %**：129 M + 37 M 次访问从 1.5~3 ns 掉到 0.3 ns 量级；
外加每函数调用少一次 `nb_scope_stack`；`nbx_scope_at` / `nbx_slot_index`
（各 1.66 亿次调用）整体删除。

**工作量**：`lower.py`（槽位分配、depth→offset、帧声明）、`emit_c.py`、`nbrt.h`、
`spec/09 §2`，半天到一天。**风险中高**：作用域语义要逐条对齐（闭包捕获、
`uninitialized`、`immutable`），但验证手段齐全（140 用例 + golden + fixpoint）。

### B. 调用机制（预估 −8 ~ −10 %）

1. **去虚化**：`nb_call` 现在是"tag 检查 → 函数指针 → arity 检查 → 间接跳转"，
   30 M 次。同模块顶层 `let f = lmb…` 的调用点目标在编译期已知时，可以直接
   emit `fn_N(env, argv, argc)`（arity 检查留在被调方，本来就有）。−3~5 %。
2. **去掉 std wrapper 一层**：`c_bind_func` 现在生成两层——`nb_c_x(av, n)` 和
   `nb_wrap_x(env, av, n)`（后者只做 `(void)env; return nb_c_x(av, n);`）。让 glue
   直接用闭包签名，wrap 就不需要了。`nb_wrap_*` 在采样里占 8 %，其中大部分是
   这个"纯转发"。−4~6 %。

**风险低**（纯生成端），半天。

### C. 模块字段编译期定址（预估 −6 ~ −8 %）

`import("std/core/array").at` / `let a = import(...); a.at` 这类访问，字段下标在
编译期完全确定（模块记录按 exports 顺序建），可以降到 `nb_rec_at(rec, k)`：
tag 检查 + 一次 load。27 M 次字段访问里大部分是模块字段。

**代价**：lower 要知道"这个 Sym 绑定到哪个模块"（在 `declare` 时记下来即可），
并拿到那个模块的 export 顺序（`order` 里有）。**风险中**：跨模块耦合，但找不到
字段时退回运行期查找，不改变错误时机。半天。

### D. 减少槽位访问次数（预估 −5 ~ −10 %，与 A 重叠）

生成端做基本块内的 CSE：同一 `(depth, idx)` 在一段平坦语句里被重复读，且中间
没有写它、没有调用（调用可能通过闭包改外层槽）→ 复用上一次的临时变量。

现在 `nb_rec_put(r, i, nb_slot_get(cur,0,0))` 这种序列里，同一个槽在一条语句内
被读两三次很常见。**风险中**：失效条件的正确性是全部难点（保守到"任何调用即失效"
就不会错，但收益也会打折）。建议**放在 A 之后**再做，A 之后单点成本降到 0.3 ns，
D 的边际收益会小很多。

### E. 零设计微调（预估 −3 ~ −5 %）

1. `nbx_key_eq` 现在是**独立函数调用**（4.7 %）：强制 inline。
2. `nb_slot_set` 每次查 `frozen[idx]` 与 `tag != UNINIT`：生成端知道这个槽是
   `let` 还是 `var`、是首次赋值还是后续赋值，可以选免检的内联版本。
3. `nb_slot_get` 的 `nbx_slot_index` 边界检查：编译期已知 `idx < n`，可以省。
4. `nb_int` / `nb_eq` / `nb_truth` 的关键分支加 `__builtin_expect`。

1~2 小时，风险接近零，`tests/golden` 的 diff 也很小。

## 3. 组合预期

| 阶段 | 预估耗时 | 相对现在 |
|---|---|---|
| 现在 | 0.598 s | —— |
| + E（微调） | ~0.58 s | −3 % |
| + B（调用） | ~0.53 s | −12 % |
| + C（字段） | ~0.49 s | −18 % |
| + A（扁帧） | **0.35 ~ 0.42 s** | **−30 ~ −40 %** |
| + D（CSE） | 0.33 ~ 0.40 s（边际） | −35 ~ −45 % |

对照：CPython 0.400 s。做到 A 就在 Python 上下，做完 D 稳定领先。

## 4. 不建议做的

- **编译挡位**：`-O3` 实测 +2 %、`-flto` 无效（复现：`build/plan_*.exe`）。
- **并行/多线程**：编译器是单线程的；产物必须逐字节确定，多线程只会引入
  调度不确定性，收益也在一个数量级之外。
- **提前换后端（S3/S2）**：语言还在长，C 后端是"改语言最便宜"的形态。等语言
  稳定、且 A~C 都做完之后再谈。

## 5. 每一步的验证清单

```sh
python tests/run.py                                  # 140 项行为回归
python tests/run.py --nblc build/mainline/nblc        # 同时也是 chain 的一环
python stage1/tests/compare.py --ref build/old/nblc \
        --build-with build/old/nblc                   # 逐字节（1014 项）
python tests/run.py --update -k shapes && git diff    # 产物形状变化必须可读
python tests/perf.py                                  # 自举时长护栏（0.7 s / 1.4 s）
python tools/prof.py --runs 6 --top 15                # 前后对比
python bootstrap.py --from build/old/nblc             # fixpoint
```

## 6. 复现这份测量的命令

```sh
# 基线
python tools/prof.py --runs 6 --top 20        # Windows: winsample；POSIX: SIGPROF
python tools/prof.py --mode trace --runs 1    # 精确的调用次数（时间不准）
# 单点成本
gcc -std=c11 -O2 -I runtime tools/microbench.c build/nbrt_*.o -lm -o build/microbench
```

## 7. 实施记录

### v3.39（E + B + C）：0.598 s → 0.39~0.41 s（约为 CPython 的 93%）

Windows 11 / gcc 16.2 / CPython 3.14，交错各跑 12 次取 median：

| 版本 | stage1 --release | 与 stage0 比 |
|---|---|---|
| v3.38 基线 | 0.598 s | 150% |
| v3.39 + E（noreturn / 免检槽位 / 分支提示） | 0.446 s | 116% |
| v3.39 + B（删 std wrap 层） | 同上（同一轮） | |
| v3.39 + C（模块字段定址） | **0.410 s** | **93%** |

**E 是这一轮最划算的一刀，而且原因很意外**：`nb_panic_msg` / `nb_panic_fmt` 没有
`noreturn` 属性。编译器因此必须假设"panic 之后还继续执行"，`nbx_want_num` /
`nbx_rec` / `nb_slot_get` 这些带 panic 分支的小函数永远内联不进去（v3.38 的
profile：`nb_slot_get` 1.29 亿次全是真函数调用）。加上
`__attribute__((noreturn, cold))` 之后它们变成三条指令的 leaf，被整体内联，
`nb_slot_get` 从 1.5 ns 掉到 0.4 ns 量级。

其余两刀：

- 槽位访问分两套（`nbx_sget` / `nbx_sset` 免掉越界与 frozen 检查）。两套都必须
  存在：给 `let` 赋值是**运行期** panic，那种位置仍走全检查版。
- std glue 直接就是闭包 ABI，删掉 `nb_wrap_*` 那层纯转发（每次调原语少一趟调用）。
- 模块字段：`nbx_rec_at(rec, k)`，下标来自被导入模块的 export 顺序。

profile 前后的变化（自采样占比）：`nb_slot_get + nbx_scope_at` 12.4% → 6~7%，
`nb_wrap_*` 8% → 0，`nb_field_c` 14.6% → 4% 上下。

### 下一步（A 扁帧）

剩下的热点是 `nbx_sget` / `nbx_sset`（约 10%）与 `nb_call`（约 7.5%）：
槽位访问仍然是"沿 parent 链找作用域 + 一次 load"，扁帧能把它压成一次
`frame[k]`。按当前的基数估算，A 之后 stage1 会落在 0.30 s 上下
（CPython 的 65~70%），要到 50% 还需要 D（块内 CSE）与一些常数级微调。

### v3.40（强制内联）：0.440 s → 0.313 s（−29%，CPython 的 88%）

这一轮不在原方案里，是 profile 指出来的：`nbx_sget`（6.96+3.51+2.40+1.76 = 14.6%）、
`nbx_sset`（4.6%）、`nb_eq`+`nb_ne`+`nb_lt`（9.6%）这些"已经写成 `static inline`"
的小函数，`-O2` **没有内联**——它给每个都留了 out-of-line 副本（profile 里能按
名字看到），热循环里每次都是一趟真调用。

改成 `NBX_LEAF`（`static NBX_UNUSED NBX_ALWAYS_INLINE`）之后：

| 版本 | 默认模式自编译 | 与 stage0 比 |
|---|---|---|
| v3.39 | 0.440 s | 124% |
| v3.40 | **0.313 s** | **88%** |

二进制 +10%（1274 KB → 1403 KB），指令缓存没成为问题。

一个测量上的教训：这台机器的绝对耗时会漂 15~20%，所以 `tools/bench.py` 让两个
被测对象**交错**跑 N 轮，报 min / median。之前用"跑一次比一次"得到的 93% 是
噪声，实际当时是 124%。

### v3.41 / v3.42：把"分层开销"一层层剥掉（0.313 s → 0.183 s，CPython 的 51%）

profile 的信任问题先修了一处：`tools/prof.py` 编 runtime 的 .o 时没带 `-g`，
采样解析不到 DWARF 就把 runtime 的耗时算到"最近的静态函数"上（v3.42 之前
profile 里那个 12% 的 `fn_2` 就是这么来的）。补上之后热点表才对得上。

| 版本 | 做了什么 | 默认模式自编译 |
|---|---|---|
| v3.40 | 13 个叶子函数强制内联 | 0.313 s |
| v3.41 | 角色转换 / `nb_len` / `nb_div` / `nb_mod` 内联 | 0.286 s |
| v3.42a | `nb_field_c` 家族强制内联 + 去掉数组的重复填充 | 0.258 s |
| v3.42b | std 内部改用私有原语绑定 | 0.209 s |
| v3.42c | `let f = c_bind_func(...)` 的调用点直调 glue | **0.183 s** |

两处最大的收益都来自"少一层"而不是"更快的一层"：

- **std 的逐字节循环原来层层绕道**：`string.mud` 的 `find` / `parse_int` /
  `format` 每读一个字节走 `at(s,i)` → `array.at` → glue → `nb_at`，一次自举
  要走几百万次。改成在模块内私有绑定 `nb_at` / `nb_len`（02 §3.0 允许，
  理由与 `panic` 相同），内部循环直接打原语。−19%。
- **调用点直调 glue**：`let f = c_bind_func(...)` 之后 `f(x)` 现在发
  `nb_c_...(NULL, a0, 1)`，不再"读槽里的闭包 → tag 检查 → 间接跳转"。
  条件是 `let` + 直接绑定 + callee 就是那个名字，所以不可能被改写，语义安全。
  −13%。

现在 stage1 的自编译（0.183 s）比冻结的 stage0（CPython，0.357 s）快一半。
剩下的热点很平：槽位读写 ≈ 23%、动态字段 ≈ 8%、`nb_call` ≈ 5%，
再往下就需要"把变量放进寄存器"级别的后端（S3/S4 的事），而不是运行时微调。

## 8. 栈与堆：现在各用了多少（v3.42）

问题：既然"数据放栈上比放堆上快"，现在的栈利用怎么样？

答案：**块作用域早就在 C 栈上，栈没有可挤的油水；真正的瓶颈是 Win64 下
`NbVal` 太大（16 字节）只能按隐藏指针传。**

### 8.1 谁在栈上，谁在堆上

| 东西 | 位置 | 一次自编译的量 |
|---|---|---|
| 块作用域（`NScope` + 槽位数组） | **C 栈**（v3.36 起） | 8 111 250 次，**0 次落堆**（只有 8 个模块 init 走 arena） |
| 临时变量、`a0[n]` 实参数组、形参 | C 栈（无 VLA，`argv` 大小全是编译期常量） | 静态帧：中位 208 B，最大 3.7 KB |
| record / array / str / 闭包 | arena（堆） | 5 327 511 次分配 |
| 逃逸的作用域（块里有 `lmb` 或 >64 槽） | arena | 可忽略 |

单点成本（`tools/microbench.c`，与空循环基线相减）：

| 操作 | 耗时 |
|---|---|
| 建一个栈作用域（n=2） | 0.48 ns |
| 建一个栈作用域（n=8） | 1.06 ns |
| arena 分配 32 B | 0.75 ns |
| arena 分配 96 B | 0.89 ns |

也就是说"堆比栈慢"在这里几乎不存在：arena 是纯 bump 指针，一次分配 0.75 ns，
和栈上建一个作用域同一量级。8.1 M 次作用域 ≈ 4 ms，5.3 M 次分配 ≈ 4 ms，
都在 183 ms 的 2~3%。**栈/堆的选择已经不是瓶颈**（代价是 RSS 峰值 162 MB，
arena 不回收）。

### 8.2 栈深度：真正需要注意的地方

默认负载（编译 `stage1/nblc.mud`）**最深只用 63.3 KB / 2 MB（3%）**。
但递归下降解析 + 降级递归的栈用量随嵌套深度线性增长：

| 输入 | 栈峰值 | 占 2 MB 保留 |
|---|---|---|
| 编译器自己 | 63 KB | 3.1% |
| 150 层嵌套表达式 | 1143 KB | 55.8% |
| **197 层（允许的上限）** | **1353 KB** | **66.1%** |

每层嵌套 ≈ 6.9 KB。所以 `nesting too deep` 那个 200 的限制**实际上是被
Windows 默认 2 MB 栈标定的**：Linux 默认 8 MB 时它很宽松，反过来如果编译器
跑在 1 MB 栈的线程里，允许的输入就会溢出。这条值得记在 `spec/09` 或
`docs/bootstrap.md` 里（要么把限制改成可配置，要么减小每层的帧）。

### 8.3 下一步最值钱的动作：把 `NbVal` 压到 8 字节

Win64 ABI 规定**大于 8 字节的聚合按隐藏指针传**，所以每个 `NbVal`
（`{int64 tag; union}` = 16 B）的传参与返回都要过一次内存：

```asm
add_one:                     ; NbVal add_one(NbVal a)
    movq %rcx, %rax          ; 返回值也走隐藏指针
    movq (%rdx), %rcx        ; 实参是从调用者的栈上读出来的
    movq 8(%rdx), %rdx
```

（Linux/SysV 把 16 字节结构拆进两个寄存器，所以 Android 那组数字本来就好一些。）

NaN-boxing 之后 `NbVal` 是 8 字节：参数/返回值直接进寄存器，槽位数组与
`memset` 减半，`nb_int` 从两次 store 变一次。按当前 profile（槽位访问 165 M
次 / 约 25%）估，收益在 8~12%。代价是全 runtime + 产物 ABI 都要改，
重新封存种子；不属于"微调"。

## 9. v4 stage2 编译器运行期热路径（2026-12）

`tools/prof.py --source stage2/nblc.mud`（Windows winsample）显示 stage2
编译器的主要热点集中在通用值操作：`nbx_rec_at`、`nb_eq`、`nb_at`、
`nb_field_c`、字符串 `format` 与 arena/数组分配。已落地的低风险 runtime
优化（不改变 ABI/字节码，不引入写屏障）：

- [x] `nb_eq`：同 tag 分派（int/str/float/null），字符串先判长度与
  对象/字节指针，<=16 字节用定长整数比较，引用检查后置；
- [x] `nb_at` / `nbx_at_i`：数组分支优先、无符号越界检查；错误路径
  提取为 cold noinline helper；
- [x] `nb_field_c`：缓存命中快路径合并校验，冷查找/错误分支 noinline；
- [x] `nbx_rec_at`：字段下标由编译器静态确定时只保留 rec tag 检查，
  直接读 `vals[k]`（动态字段访问仍走 `nb_field_c`）；
- [x] `nbx_len_i` / `nbx_lget` / `nbx_sget` / `nbx_lset_ro`：冷错误路径
  noinline；
- [x] `nb_arity` 内联进 `nbrt.h`，消除每次函数入口的跨编译单元调用；
- [x] 按位/移位/逻辑非原语（`nb_and/or/xor/not_bits/shl/shr/not`）内联进
  `nbrt.h`，消除 runtime 跨编译单元调用；
- [x] `nbx_int_arg` / `nbx_float_arg` / `nbx_str_arg` 内联进
  `nbrt_internal.h`，runtime 各原语实参检查免跨 TU 调用；
- [x] `nb_field_c` / `nbx_field_index` 去掉冗余 `shape == NULL` 检查
  （记录构造器始终设置 shape 的不变量）；
- [x] `nbx_rec_at` / `nb_at` / `nbx_at_i` / `nbx_rec_put_u` /
  `nbx_arr_put_u` / `nbx_set_at_i` / `nb_set_at` 改为 `NBX_LEAF` 强制内联；
- [x] `nb_float` / `nb_null` / `nb_add` / `nb_sub` / `nb_mul` /
  `nb_negate` 与 `nbx_cmp_ib` / `nbx_len_i` / `nbx_to_int_i` /
  `nbx_unbox_i` / `nbx_unbox_f` / `nbx_cast_fi` / `nbx_cast_if` /
  `nbx_to_float_d` / `nbx_rec_val` 改为 `NBX_LEAF` 强制内联；
- [x] `nbx_arena_bump` 快路径内联进 `nbrt_internal.h`（慢路径建新块），
  消除 runtime 各编译单元分配时的跨 TU 调用；
- [x] `stage2/std/core/string.mud`：`format` 改为直绑 runtime
  `nb_format_values`；runtime 内两遍扫描校验并拼接，提供空模板/无花括号零拷贝、
   `"{}"` 零分配和单占位符带字面段快路径；错误文本保持；
- [x] `stage2/std/core/string.mud`：`to_string` / `slice` / format 直绑 runtime，
  删除 nblang 包装与未用 type import；`string` 通过 `--strict-std`；
- [x] `nb_vec_push` 快路径内联到 `nbrt.h`（共享 `nbx_vsh/vib/vis` 形状缓存），
  慢路径/首块扩容走 `nbx_vec_push_slow`；`stage2` 的 `vec.push` 直绑 runtime；
- [x] `stage2/std/core/map.mud`：`__hash_str` 本地长度、查找/插入/删除循环
  局部化字段、移除 `__hashed` 包装；`io.say/print` 有限类型集合参数使 `io`
  通过 `--strict-std`；
- [x] `tests/bootstrap_new.py` 的 stage2 可执行文件构建默认启用
  `-O3 -flto`（链接期内联 runtime 跨编译单元调用，实测较 `-O2 -flto`
  median 约 97%）。

当前自编译基准（`tools/bench.py --reps 5 --release --baseline stage0/nblc.py
--guardrail 25`）：stage2 编译器约为 stage0 的 min/median **22%**，
guardrail PASS；生成物体积与 golden 随 runtime 改动同步重新封存。

typecheck 类型节点 `Node.kind` 整数化之后的最新 winsample 剖析
（`--runs 2 --top 12`，233 samples）热点：`nbx_rec_at` 10.3%、
`nb_eq` 7.3%（整数化的字符串 kind 比较占比明显下降，之前为 18.8%）、
`nb_field_c` 6.0%、`fn_74` 6.0%、`fn_153` 5.2%、`nbx_vec_push_slow`
4.7%、`nb_format_values` 3.9%、`nbx_rec_put_u` 3.0%、`nb_vec_push` 2.6%、
`fn_523` 2.2%、`nb_arr_new_u` 2.2%、`nb_vec_to_arr` 1.7%。
已尝试并回退的负收益实验：
- 把 `nb_eq` 跨类型/引用/浮点分支提取到 `nbx_eq_slow`（median 慢约 2–5%）；
- 把 `nbx_field_c_lookup` 从 cold/noinline 改为 `NBX_LEAF` 强制内联（median 慢约 1%）；
- 给 `nbx_vec_push_slow` 增加容量缓存（跨编译单元协调复杂且收益为噪声，回退）；
- 把 `vec.get` / `vec.set` 改为 runtime `nb_vec_get` / `nb_vec_set` 并在
  `stage2/std/core/vec.mud` 直绑：由于 `vec.get` 是导出的 c_bind 值，调用仍经
  `nb_c_std_S_core_S_vec_g7` glue，剖析中 glue+`nb_vec_get` 合计约 19%，
  相对原来的 nblang 直接 lambda（fn_74+fn_153 约 11%）更差，已回退；
- 随后改为私有 c_bind + 导出 lambda 包装（让调用方仍直接调 fn，fast path
  内联进 `nbrt.h`，慢路径 `nbx_vec_get_slow`）：带 shape cache 版本 median
  仍慢约 1–2%，已回退；再试直接按 vec 规范字段顺序读 `vals[0]/vals[1]`
  的内联 fast path，两次测量分别 median 98% 与 101%（噪声范围内），
  不值得引入 header/golden/seed 变更，同样回退。
