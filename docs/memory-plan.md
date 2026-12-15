# 内存回收方案（v3.43 之后）

## 0. 问题与目标

**问题**（实测，见 `docs/perf-plan.md` §8）：语言值全部来自只增不减的 arena。
短命程序（编译器，0.183 s）无所谓；长命程序的总分配量与总工作量成正比：

| 场景 | 分配次数 | 累计分配 |
|---|---|---|
| 自编译 `stage1/nblc.mud`（release） | 5 134 177 | **136.9 MB** |
| 只是 import 三个 std 模块再跑一个循环 | 323 277 | 8.4 MB |
| 200 000 次 `string.format("item {} of {}", [i, 12345])` | 2 800 147 | **51.5 MB**（258 B/轮） |

按 10 万轮/秒，最后一行就是 **26 MB/秒**、约 1.5 GB/分钟。没有回收，
"每处理一个事件就 format / 造 record / 造闭包"的服务跑不了多久。

**硬约束**（这是方案成立的前提）：

1. **编译器自己不能变慢**：当前 0.183 s / 冻结 stage0 的 51%，不许因为 GC 回退；
2. **不改 `NbVal` / 对象布局 / 生成代码的调用形状**：否则 ABI、`compare.py`、
   golden、自举种子链全部要重做；
3. **不能在热路径上加写屏障或引用计数**（`slot` 读写 1.65 亿次、字段访问 2700 万次）；
4. **不能要求生成代码维护根表**：FFI 传出的裸指针大量停在 C 栈/寄存器里。

**结论**：做**可启用、默认关闭的保守标记-清除 GC**，元数据走旁路（每 16 字节
1 字节），分配快路径保持 bump。默认关闭时编译器零开销；长命程序启用后 RSS
有界，稳态开销估计 2~5%。另配两处"源头减量"（零成本）先做。

---

## 1. 总体形状

```
                    ┌─ GC 关（默认，编译器/短命程序）
nbx_arena_alloc ────┤    纯 bump，与今天逐指令相同（只多一个预测不跳的分支）
                    └─ GC 开（长命程序）
                         bump + 写 1 字节元数据；块耗尽时按阈值触发标记-清除
```

- **激活**（二选一）：
  - 环境变量 `NB_GC=64M`：`nb_startup` 里读，**第一个分配之前**就开 → 所有对象
    都在受管堆里，无需"旧块"概念（推荐给服务/守护进程）；
  - `std/core/gc.enable(limit)`：运行期任意时刻开。开启前已存在的块（比如
    std 初始化的 8.4 MB）变成 **pinned 旧块**：永不回收，但每次 GC 作为额外
    根做**保守扫描**（8 MB ≈ 100 万字，约 1 ms）。旧块里指向新堆的指针不会丢。
- **触发**：只在分配慢路径（当前块装不下）检查 `bytes_since_gc >= limit`。
  快路径一个字节都不多碰。`NBX_GC_STRESS=1`（runtime 编译开关）时每次分配都收，
  用来把漏根问题炸出来——这是独立于生成 C 的编译宏，不改产物。
- **回收**：非移动标记-清除。**不移动**是关键简化：保守找到的根不用改写，
  FFI 的 `char*` / 游标指针（内部指针）也能照常保活。

---

## 2. 堆布局与元数据

块还是今天的 `NbxBlock`（1 MB、16 字节对齐、`malloc` 出来的块链）。每块多一块
旁路元数据 `meta[cap / 16]`：

```
meta[granule] = 0      该 16 字节粒度不是对象起点
             = type+1  对象起点；type ∈ { STR, ARR, REC, CLOSURE, SCOPE, HANDLE, BLOB }
```

- 写入时机：`nbx_arena_alloc` 返回前一行 `meta[(p - mem) >> 4] = type + 1`。
  分配器里 `p`、`mem` 本来就在寄存器里，隔离测这条多花 0.5~1 ns/次
  （5.1M 次 ≈ +2.5~5 ms，即编译时间的 **+1.4~2.7%**）。
- 代价：**1 字节 / 16 字节 = 6.25% 堆内存**；换掉对象头方案（平均对象 25.5 B，
  加 8 字节头是 +31%）。
- 对象大小不用存：同一块里对象顺序连续，起点到下一个起点就是大小；末对象到
  `used`。
- **GC 关闭时元数据不写**：`if (NBX_UNLIKELY(nbx_gc_on)) meta[...] = ...`。
  编译器（默认关）实测增量 ≈ 0.1 ns/分配（5.1M 次 ≈ 0.5 ms，+0.3%）。
  开着 `NB_GC` 启动时所有块都有元数据；`enable()` 后开的程序，旧块没有元数据
  → 进入 pinned 列表走保守扫描（见上）。

---

## 3. 根（roots）

只有三处，**全部不需要生成代码写根表**：

### 3.1 C 栈（保守扫描）

GC 在分配点触发时，从 `setjmp`（把寄存器刷到栈上）之后的当前 RSP 到
`StackBase` 逐字扫描：

```
for (word in [rsp, stack_base)) {
    if (word 落在某个受管块的地址范围内) {
        obj = 包含 word 的对象（起点直接用；内部指针的话在 meta 里向前找最近的
             非零字节 —— 这就是 slice 的 bytes 指针、C 里的游标指针）；
        if (obj 还没标记) 压入标记栈;
    }
}
```

- 栈只有 63 KB（实测，正常编译）~ 1.35 MB（197 层嵌套的极端输入）。
  8192 个字的范围判定用"最小/最大堆地址"先过滤，几乎全不命中，成本 < 0.1 ms。
- 为什么必须保守：局部量是生成的 C 里的 `NbVal t0;`、实参 `NbVal a0[2]`、
  栈作用域的槽位数组、FFI glue 里的 `char *buf` / `void *p` 游标。C 编译器
  随便把它们放寄存器或栈槽；保守扫描让这些**全部**活着，不用改 codegen。
- 假阳性（整数撞成堆地址）只会多留垃圾，不会误回收。

### 3.2 静态根：模块记录

`nb_mod_*` 是生成 C 里的静态 `NbVal`。`emit_c` 多发一行注册：

```c
static NbVal *const nbx_globals[] = { &nb_mod_a, &nb_mod_b, ... };
/* main 开头 */ nb_gc_add_globals(nbx_globals, N);
```

- 每程序一行、每模块一个指针，无运行时代价（未启用 GC 时函数立刻返回）。
- 静态 `NbStr nbx_lit_*` 的字面量表不是堆对象（`bytes` 指向静态区），
  不在受管块范围 → 扫描直接忽略。

### 3.3 旧块（只在 `enable()` 晚于首次分配时存在）

pinned 旧块的全部字节做保守扫描（同 3.1 的字扫描规则，但对象边界不知道，
命中粒度是"可疑指针"）。旧块里的对象本身永不回收，但它们指向新堆的指针会被
标记，所以**旧对象往新堆里写值不会丢**（`var` 全局、模块记录字段、被 push 的
数组……`enable()` 之后都照常工作）。

---

## 4. 遍历规则（按类型）

标记栈里存"对象起点"。出栈后按 `meta` 里的 type 精确遍历**它自己的字段**
（字段类型由结构定义知道；字段里的值靠 `NbVal.tag` 精确）：

| type | 遍历 |
|---|---|
| `BLOB` | 无（bytes / items / fields / slots 等原始区；只保活，不扫内容） |
| `STR` (`NbStr`) | `bytes` 若落在堆内 → 按内部指针标记所在 BLOB |
| `ARR` (`NbArr`) | `items` 若在堆内 → 标记 BLOB；`items[0..len)` 每个 `NbVal` 按 tag 标记（`items == NULL` 时跳过） |
| `REC` (`NbRec`) | `f` 若在堆内 → 标记 BLOB；每字段 `klen>0 && key` → 标记 key 所在 BLOB；`v` 按 tag 标记（`key==NULL` 的未填字段跳过） |
| `CLOSURE` | `env`（`NScope *`）→ 标记/遍历 SCOPE |
| `SCOPE` | `parent` → SCOPE；`slots` → BLOB；`slots[0..n)` 每个 `NbVal` 按 tag 标记（栈作用域的 `slots` 指向 C 栈数组，不在堆内 → 跳过，那些 `NbVal` 本身会被 3.1 的栈扫描看到） |
| `HANDLE` | `p` 若在堆内（`c_bind_alloc`、`out_bytes` 缓冲）→ 按内部指针标记所在 BLOB；指向 `malloc`/C 静态的忽略 |

`NbVal` 按 tag 分派：`INT/FLOAT/NULL` 无；`STR/ARR/REC/FUNCTION/HANDLE` 取 `u.p`
进对应遍历。`UNINIT(-1)` 无。

**不需要扫描 tenured/旧堆的引用图**（除了 pinned 旧块）：根出发就够，因为
对象之间只有上面这些有类型的边，全部覆盖。

---

## 5. 清扫与分配

- **标记位**：每块一个位图（1 bit / 对象或直接借用 `meta` 的高位？—— 用 meta
  字节最高位 `0x80` 当标记位，不额外占内存；清扫时清掉）。
- **清扫**：逐块遍历 `meta` 找起点，未标记的对象按大小类进空闲链表
  （32/48/64/96/128/192/256/384/512/1024/…，超过 1 KB 的直接进大块链表或
  单独 free 块）；**整块一个活的都没有 → `free(块)` 还给 OS**（RSS 真降）。
  清扫 1 MB 块的 `meta` 是 65536 字节的顺序扫描，微秒级；死对象入槽按几 ns/个。
- **分配（GC 开）**：
  1. 当前块 bump 区域够 → bump（**与今天同一条快路径**）；
  2. 不够 → 若 `bytes_since_gc >= limit` 先 `collect()`；
  3. 取对应大小类的空闲槽（pop）；没有 → 新开 1 MB 块（同今天）。
- `bytes_since_gc` 在每次分配加请求字节数（GC 关时不需要维护——`gc_on` 分支
  里加）；`collect()` 后归零，`limit` 由 `gc.limit(n)` / `NB_GC=n` 设。
- 不移动 → 无 forwarding、无指针改写、无碎片压缩；共享（slice 借原字节）
  靠"内部指针标记所在 BLOB"天然保活。

---

## 6. 安全不变式（GC 只在分配点发生 + 构造器不留洞）

GC 只在 `nbx_arena_alloc` 的慢路径发生，所以只需要保证：**任何一次分配发生在
某对象半成品阶段时，那个半成品在元数据/字段层面是"合法"的（指针为 NULL、
`NbVal` 是 tag 合法的值）**。逐条核对现有构造器：

| 构造器 | 半成品窗口 | 现状 | 处理 |
|---|---|---|---|
| `nb_rec_new` | `r->f = nbx_alloc_mul(...)` 的**求值顺序**：分配发生在赋值之前，此时 `r->f` 未初始化 | 若 `r` 被保守扫描到会按垃圾指针遍历字段 | 先 `r->f = NULL;` 再分配 |
| `nb_scope_new` | 同上：`s->slots = nbx_alloc_mul(...)` 分配时 `s->slots` 未初始化 | 同上 | 先 `s->slots = NULL;` |
| `nbx_arr_alloc` | 同上：`a->items = nbx_alloc_mul(...)` 分配时 `a->items` 未初始化 | 同上 | 先 `a->items = NULL;` |
| `nb_rec_key` | 复制 key 的分配时，record 其余字段是 `key=NULL/v=null` | 遍历按 `klen>0 && key` 跳过 | 无需改（加 guard） |
| `nbx_arr_alloc`（`nb_filled` / `grow` 用） | 元素区分配之后、调用方填充之前元素未初始化 | 期间**没有分配**（填充循环纯写） | 成立（`grow` 复制/补 null 同样无分配）✓ |
| `nb_from_bytes` | `buf` 是栈上原始指针，GC 在 `nb_str` 分配时触发 | 保守扫描保活 ✓ | 无需改 |
| `nb_join` | 目标 `buf` 游标在 C 栈上 | 保守扫描保活 ✓ | 无需改 |
| `nb_handle_from` / `or_null` | 单次分配后立刻写 `p`，无窗口 | `p` 若垃圾也只是范围判定 | 建议 `h->p = NULL;` 先置 |
| `nb_closure_new` | 单次分配后立刻写字段，无窗口 | — | — |
| `nbx_arg_str_slow` / `out_bytes` | arena 缓冲指针在 C 栈/glue 变量 | 保守扫描保活 ✓（包括 FFI 期间） | 无需改 |
| 旧块（`enable()` 晚开） | 无元数据 | 整块保守扫描，不遍历结构 | 只标记可疑指针，不按类型走 |

一句话：**补 3 处"先置 NULL 再分配"（`r->f` / `s->slots` / `a->items`）+
`items==NULL` / `key==NULL` 两个 guard**，其余已满足；用 `NBX_GC_STRESS` 每次
分配都 GC 跑全套测试来证明没有漏。

---

## 7. 性能预算（都来自本机实测）

| 项 | 数值 | 说明 |
|---|---|---|
| 分配快路径，**GC 关**（编译器） | +0.1 ns/次 → **+0.5 ms** / 183 ms（+0.3%） | 一个预测不跳的 `if (gc_on)` |
| 分配快路径，**GC 开**（长命程序） | +0.5~1 ns/次（写 1 字节 meta） | 隔离原型：0.43 → 1.4 ns（含地址计算，实际分配器里更少） |
| 栈扫描 | < 0.1 ms / 次（63 KB 栈） | 范围过滤后几乎不命中 |
| 标记 | 正比于**活对象**（长命服务通常很小） | |
| 清扫 | 32 MB 垃圾 ≈ 100 万对象 ≈ 3~8 ms | 阈值 64 MB → 每分配 64 MB 收一次 |
| 稳态开销（长命、GC 开） | **约 2~5%** | 换来 RSS 有界：≈ 活集 + 阈值 + 6.25% meta |
| 内存（GC 开） | +6.25% meta + 保守假阳性（通常 5~15%） | 旧块 pinned 另算（仅 `enable()` 晚开时） |
| **短程序 / 编译器** | **0 变化** | 生成 C 只多一行根注册（无运行时成本），`compare.py` 1014 项、golden、自举种子链全部照旧 |

**对照现状**：长命程序今天的内存是 `O(总工作量)`（200k 次 format = 51.5 MB，
2M 次 = 515 MB）；启用后变成 `O(活集 + 阈值)`。这是质变，代价 2~5% + 6% 内存。

---

## 8. 分步实施

### Phase A：源头减量（零风险、零热路径成本，先做，1~2 天）

A1 **闭包捕获瘦身**（编译期）：现在 `lmb` 捕获的是 `cur`（整条作用域链），
而且块里有 `lmb` 就整块走 arena。长命闭包会把它定义处的整条链拖住；循环里
造闭包每轮一块 arena。改法：只把被捕获的绑定装箱（box）到堆，闭包只抓这些
盒子——"捕获是引用"的语义不变（共享的是盒子）。
A2 **`nb_arr_grow` 在原地延长**：spec 02 §3.3 已经允许"元素区在 arena 顶端时
原地延长"，现在实现是复制（每次扩容留一份旧缓冲区）。加上顶端判断即可。
A3 （可选）`format`/`to_string` 再合掉几处临时分配（现在一次 format 仍 14 次
分配 / 258 B）。

A1 是必须的：即使有 GC，"长命闭包 → 整条作用域链"也是**活数据**而不是垃圾，
GC 不会回收。

### Phase B：GC 骨架（2~4 天，只动 runtime + 一处 emit_c）

B1 `runtime/nbrt_core.c`：`meta` 随块分配；`nbx_arena_alloc` 接收 type
（`nbx_arena_alloc_t(type, n)`，保留旧函数给 blob）；`nbx_alloc_mul` 取 blob
type；各构造器传自己的 type；`nbx_gc_on` / `nbx_gc_limit` / `bytes_since_gc`。
B2 `runtime/nbrt_gc.c`（新文件）：栈扫描（`setjmp` + TEB StackBase）、
指针判定与内部指针回溯、标记栈、按 §4 的类型遍历、`meta` 高位的标记位。
B3 清扫：`meta` 顺序扫描 + 大小类空闲链表 + 整块 `free`；阈值触发；
`nb_gc_collect()`。
B4 根注册：`emit_c` 在 `main` 前发 `static NbVal *const nbx_globals[] = {...}`
并调 `nb_gc_add_globals`（`nb_mod_*` 列表；只有一行，无运行时成本）；
`runtime/nbrt.h` 声明 `nb_gc_add_globals`。
B5 `std/core/gc.mud`：`enable(limit)` / `collect()` / `limit(n)` / `stats()`
（薄绑定到 runtime）；`nb_startup` 读 `NB_GC` 环境变量。

### Phase C：验证（与 B 同步，2 天）

C1 **GC stress**：runtime 用 `-DNBX_GC_STRESS` 编（独立于生成 C），每次分配
都 `collect()`，跑全套 `tests/run.py --nblc`、`compare.py`、`bootstrap.py`
——这是抓"构造器半成品/漏根"的标准手段。
C2 **RSS 上界用例**（进 `tests/perf.py`）：200k 次 format，启用 GC 后峰值 RSS
< 20 MB 且耗时 < 1 s；不启用的对照 > 45 MB。
C3 **长命压测**：随机图（record/array 互指、环）、循环里造闭包、字符串 slice
共享大串、handle/FFI 指针、panic 中途、`enable()` 晚开（旧块 pinned）——
都要在 GC 反复收后结果正确且 RSS 平稳。
C4 调默认阈值与开销；把实测写回本文件与 `docs/perf-plan.md`。

### 验证清单

```sh
python bootstrap.py --from build/old/nblc -o build/mainline/nblc
python tests/run.py --nblc build/mainline/nblc                # 140 项行为回归
python stage1/tests/compare.py --ref build/old/nblc           # 逐字节（生成 C 只多根注册）
python tests/run.py --nblc <stress 版编译器>                  # runtime 用 -DNBX_GC_STRESS
python tests/perf.py                                          # 含 RSS 上界用例
python tools/bench.py --reps 12                               # 编译器不因 GC 回退
python tools/prof.py --runs 6                                 # 栈/RSS 报告
python tools/anchor.py --nblc build/mainline/nblc seal && python tools/anchor.py chain
```

---

## 9. 风险、限制与不做的事

- **保守扫描假阳性**：只多留垃圾、绝不误回收；典型 5~15% 额外存活。
- **非移动**：碎片靠"大小类复用 + 整块释放"消化；极端大小混合下可能不完美，
  需要时可加"块内 compaction"（得不移动根，难度高——先不做）。
- **不管 `std/c/stdlib` 的 malloc/free**（显式释放路径照旧）；`handle` 指向的
  `c_bind_alloc`/`out_bytes` 内存在堆内会被保活，`malloc` 的不在受管范围。
- **无终结器、无弱引用**；文件/目录 handle 仍显式 close。
- **不做**：
  - 分代/增量 GC：要写屏障，`set_field`/`set_at` 每次多几 ns，违反约束 3；
  - 引用计数：`slot_set` 3 500 万次 + 容器写，热路径直接崩，且模块记录/闭包
    天生成环；
  - 精确根表 / 影子栈：要么每次调用登记（13M 次调用 × 1~2 ns，+7~14%），要么
    栈映射 + 帧遍历（改 codegen + 平台 unwinding）——保守扫描零成本拿到同样效果；
  - `region` 显式区域：可作**备选**（零成本、确定性、但要用户守"值不逃逸"
    纪律，且不像 GC 那样自动处理"存进外层容器"）。若只想要"循环里处理完
    就扔"的确定性回收，区域 + A1/A2 也够用；但通用垃圾问题要 GC。

---

## 10. 结论

- **编译器/短命程序**：零成本（默认不启用，快路径只多一个预测分支）。
- **长命程序**：启用后 RSS 从 `O(总工作量)` 变 `O(活集 + 阈值)`；代价是分配
  +0.5~1 ns、6.25% 元数据、每 64 MB 垃圾一次 3~8 ms 清扫（稳态 2~5%）。
- **实现面**：只动 runtime（新 `nbrt_gc.c` + 分配器记账）+ 一行 `emit_c` 根注册
  + 一个小 std 模块；不改 `NbVal`、不改对象布局、不改算子/槽位/调用路径、
  不需要写屏障，所以 `compare.py` 逐字节、golden 形状、自举种子链都不受影响。
- **顺序**：先做 Phase A（闭包捕获瘦身 + 数组原地扩容，零风险），再做 Phase B/C。

---

## 11. 常见问题：能不能用"计数 + 某个调用时自动清理"？

**计数当触发条件：可以，而且就是本方案的触发方式。**
`bytes_since_gc += n`，在检查点 `if (bytes_since_gc >= limit) collect()`。
因为根用保守栈扫描，**任何执行点都可以是安全点**（不需要编译器预先发根表），
所以检查点想放哪都行：

- 放在**分配慢路径**（当前块装不下时）：热路径零成本，推荐；
- 放在**函数入口 / 循环回边**：也安全，实测一个预测不跳的检查是 0.11 ns/次；
  只是没必要（分配慢路径本来就在那儿）。

**计数当"清理"的依据：不行。** 计数器只知道"分配了多少"，不知道"谁还活着"。
反例：

```nblang
let cache = vec.new();                 ;; 外层容器
var i = 0;
while i < 100000 {
  let s = string.format("k{}", [i]);   ;; 每轮 258 B
  if i % 1000 == 0 { vec.push(cache, s) };  ;; 每 1000 轮留一个
  i = i + 1
};
```

累计到 25 MB 时若"重置 arena"，`cache` 里那些 `s` 就变成悬垂指针
（use-after-free），后面读 `cache` 会读已复用的内存。会留下引用的情况远
不止这一种：

- 存进外层 `let` / `var` 槽位（包括模块全局）；
- 存进 `rec` / `arr` 字段、`vec` 的块；
- 被 `lmb` 捕获（闭包 `env` 指向作用域链）；
- 从函数 return 给调用者；
- 传给 FFI（`handle`、`out_bytes` 借出的缓冲）。

计数无法区分"死人"和"活人"——除非程序已经结束（那时也不需要清）。
**这就是为什么回收需要"存活判定"：要么追踪（从根出发）、要么引用计数、
要么静态纪律（region / 逃逸分析）。**

**那"每对象计数"（引用计数）呢？** 也不行，三条硬伤：

1. **热路径**：一次自编译有 9700 万次 `nbx_sget`（值复制）、2400 万次
   `nbx_sset`、1300 万次 `nb_call` 的实参数组写入、760 万次字段读。
   每个复制/写入 +2~5 ns 就是 **几秒**（当前全程 0.183 s），51% 指标直接没了。
2. **环**：模块记录 → 闭包 → `env`（`NScope`）→ slots → 模块记录，天生成环；
   引用计数对环完全失效，还要再加一个试删除/追踪环收集器——又回到 GC。
3. **需要对象头**：`NbStr` / `NbArr` / `NbRec` 都没有计数字段，加头是 +31% 内存。

**"每次调用时建临时 arena、返回时丢掉"（call-scoped arena）呢？**
这是另一种看着像计数的方案，但有同一个逃逸问题：返回值可以拷给调用者
（这还行），可**存进外层容器 / 全局 / 闭包**的那些值也会被一起丢掉。
要安全就得做逃逸分析（无类型动态语言里不可靠）或者"存进外层时深拷贝"
（破坏别名语义：改一个 alias 看不到另一个）。所以它只能作为**显式的**
`region` 纪律（谁分配谁负责不逃逸）给想要确定性回收的人用，不是通用解。

**合起来的结论**：计数负责"**什么时候**收"，追踪负责"**收什么**"。
本方案 = 字节计数触发 + 保守栈根 + 按类型遍历 + 标记-清除清扫。
