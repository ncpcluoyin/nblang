# 类型系统与静态形状：落地计划（v3.43 之后）

对应规范：`spec/11-types.md`（绑定固定类型、`lmb` 箭头类型、record 结构形状）。
本文是**实施路线**，含数据、依赖、分阶段验收与风险；规范改动清单在文末。

## 0. 决策（已定）

1. **`var` 是"固定类型的可变绑定"**，不是"变量无类型"：
   `var x = 1; x = "s"` 不再合法（类型错误）。`let` 仍只读。
   （改规范 `00` §5、`01` §3.2；改 `tests/cases/scopes.mud`。）
2. **`lmb` 绑定得到箭头类型** `lmb(let x, …){ …; m } : (T₁,…,Tₙ) -> R`：
   参数类型由函数体内用法推断，返回类型由块尾值/`return` 推断
   （`00` §6、`01` §2/§3.3、`11-types.md` §3）。
   函数值可以换绑（`var f`），但必须换到**类型兼容**的函数。
3. **`lmb`/`?` 兜底**：动态位置来的未知值不报错、不猜，退回运行期检查。
   按类型分派的 `is`/`type_of`/`match` 不做收窄。
4. **record 保持 record**（语法不变），字段名元数据从对象搬到**编译期静态
   shape 描述符**；`map` 保留给动态键，两者职责不重叠（map 内部就是
   `record[keys,vals,slots,size]`，形状化后同样受益）。
5. **不引入类型注解语法**；「声明 struct」留作类型系统成熟后的可选项，不是
   前置条件。

## 1. 为什么先做静态形状（T1），再做推断（T2）

- 静态形状**不需要类型系统**就能做：字段名在源码里都是字面量（`p.x`、
  `record[x: e]`），编译器在 lower 阶段就知道每个字面量的字段表；
- 它直接兑现内存/性能收益（见 §2）；同时它产出的 shape 表就是 T2 的结构
  类型形状信息；
- 推断 pass 是整程序的约束求解，工作量大、需要先用「只优化不拒绝」的灰度
  模式跑通全量测试；把形状化先落，推断可专注在类型流上，两者互不阻塞。

## 2. T1：record 静态形状（✅ 已实现，v3.44）

实现结果（Windows / gcc 16.2 / CPython 3.14，交错 12 次取 median）：
字段名进编译期静态描述符，对象 `{shape*, vals}`，`nb_rec_key` 从新产物消失；
`tests/run.py --nblc` 140 passed、stage0（旧 codegen + 新 runtime 动态形状兼容）
136 passed + 2 skipped；`compare.py` 4 项全 0 差异；anchor 种子重封 + chain OK。
自编译 **0.183 s → 0.176 s**，相对 stage0（CPython 0.450 s）从 51% → **39%**；
峰值 RSS **162 MB → 139 MB**（约 −23 MB，与估算一致）；`nb_field_c` 占比降到 5%。
下面保留原设计与验收记录供后续 T2/T3 对照。

### 2.1 现状与代价（实测/估算）

一次自编译（release）分配 5 134 177 次 / **136.9 MB**；其中 `nb_rec_new`
158 901 条，`nb_rec_key` / `nb_rec_put` 各 683 575 次（平均 **4.3 字段/条**）：

| 项 | 现状（每字段） | 形状化后 |
|---|---|---|
| 对象字段区 | `NbField{key*, klen, NbVal}` = **32 B** | `NbVal` = **16 B** |
| 字段名 | 每对象带指针+长度，`nb_rec_key` 把名字**复制进 arena**（68 万次） | 静态 shape 描述符里一份，全局共享、去重 |
| 记录头 | `{n, f*, hint}` = 24 B | `{shape*, vals*}` = 16 B |
| 字段访问 | `nb_field_c`：缓存下标 + `klen`/指针/`memcmp` 比较 | 编译期下标；动态形状时一次 shape 比较 |
| 估算占用 | ≈ 37 MB（字段区 22 + 头 3.8 + key 复制 ~11） | ≈ 13.5 MB |

→ 一次自编译约省 **23 MB（arena 的 −17%）**，字段访问少一次字符串比较，
GC/逃逸分析里也不必跟踪字段名指针。

### 2.2 运行时形状

```c
typedef struct NbShape {
    int64_t n;
    const char *const *names;   /* 字段名（静态） */
    const int64_t *klens;       /* 字段名长度（静态） */
} NbShape;

typedef struct NbRec {
    const NbShape *shape;
    NbVal *vals;                /* n 个值，紧挨着分配（或单独 blob，按分配器布局） */
} NbRec;
```

- 新增 `nb_rec_new_shape(const NbShape *shape)`（分配头 + `n*16` 的值区）；
  `nb_rec_key` 不再需要：字段名由 shape 提供。
- `nb_rec_put(rec, idx, v)` 不变（按编译期下标写）；`nbx_rec_at(rec,k)` 不变
  （v3.39 的模块字段定址直接受益）。
- **动态访问保留**（语义不变）：
  - `nb_field(rec, key, klen)` / `nb_set_field` / `nb_has_field`：在
    `rec->shape->names` 里按名字查找（编译器 AST 遍历用，非热路径）；
  - `nb_keys(rec)`：用 shape 的名字表建 `arr<str>`（可预生成每 shape 一份）；
  - `nb_field_c` / `nb_set_field_c`（每调用点缓存）：缓存改成
    `{const NbShape *shape; int64_t idx;}`：先比 shape 指针，命中直接取
    `vals[idx]`；不命中按名字查 shape 表再记下。
- **向后兼容**（必须，因为 stage0 冻结、旧编译器产出的 C 用旧 API）：
  - 保留 `nb_rec_new(n)` + `nb_rec_key(rec,i,key,klen)`：懒建一个**动态
    shape**（名字数组在 arena 分配），`nb_rec_key` 填名字；值区按 `n` 先留好。
    旧编译器 / stage0 产物（`tests/run.py` 默认路径）继续跑通，语义不变。
  - 新编译器只为新产物发 `nb_rec_new_shape` + `nb_rec_put`（不再发
    `nb_rec_key`）。所以 `-ir` / golden 快照会变（可 review 的 diff）。
  - `compare.py --ref <旧版>` 逐字节比对会因 codegen 不同而需要改成“同一
    编译器、不同编译挡位”之类的对拍；`bootstrap.py` 的 fixpoint 检查要容忍
    **一轮代码生成切换**（种子/旧版产出旧形状，新版产出新形状，之后两轮
    相同即通过）——`anchor.py chain` 已经是这个语义（v3.38 改的），把
    `bootstrap.py` 的轮间比较改成同样规则。

### 2.3 编译器改动

- `lower.mud`：`Record` 字面量 / 模块记录之前发 `nb_rec_key`，改成收集字段
  名与长度、生成静态描述符（放入 `ctx.statics`）：`nbx_sh_K` 名字数组 +
  `nbx_skl_K` 长度数组 + `const NbShape nbx_shd_K = {n, ...}`；发射
  `t = nb_rec_new_shape(&nbx_shd_K);` + 逐字段 `nb_rec_put`。
- 导出记录（模块记录）同样是静态 shape（export 名单已知，v3.39 已按顺序）。
- `emit_c.mud`：形状描述符按静态表打印；`nb_mod_*` 的字段访问已有
  `nbx_rec_at`，无需改。
- 去重：字段名表与形状描述符按内容去重（编译器内小的 `map` 即可），产物
  确定性保持（按首次出现顺序编号，09 §10 的规则）。
- `std/core/record.mud`：四个绑定不变（仍走运行期按名 API）。
- `nbrt.h` 增补 `NbShape`、`nb_rec_new_shape`；`nbrt_data.c` 改 `NbRec`
  布局与上述函数；`nbrt.h` 不能有注释、只加宏/声明（09 §8、测试 static 检查）。

### 2.4 验收

- `tests/run.py --nblc build/mainline/nblc` 140 项全过；`--update` 后 golden/
  `-ir` 的 diff 只有"去掉 rec_key、加 shape 描述符"这一类；
- `tests/run.py`（冻结 stage0）仍全过 → 旧 API 兼容成立；
- `bootstrap.py` 两轮 fixpoint（容忍一次 codegen 切换）与 `anchor.py chain`
  通过；重新 seal 种子；
- `tools/prof.py --runs 6`：`nb_rec_key` 消失、`nb_field_c` 占比下降；
  分配字节计数（临时 `-DNB_COUNT` 或 `count_nblc`）136.9 MB → ~114 MB；
  `tools/bench.py` 自编译不回退（预期略快）。

## 3. T2：整程序类型推断（规范 `11-types.md`）

### 3.0 T2a 进展（✅ 推断 pass 已落地；v3.54 起默认接入流水线）

`stage1/typecheck.mud`（约 1000 行 nblang）实现：类型节点表 + 变量约束/统一
（含 occurs check 防递归类型）、重载运算符的延迟规则（`+`/`at`/`slice`）、
`lmb` 箭头类型（参数/返回变量，体内使用与调用点统一）、record 结构类型、
模块记录类型、`c_bind_*` 角色→类型与特殊原语表（`nb_len`/`nb_at`/`nb_filled`/
`nb_arr_grow`/`nb_slice`/`nb_keys`…）。**T2a 只推断不拒绝**：失配计数不报错，
通过 `NBLANG_TYPES=1` 环境变量触发并在 stderr 打印摘要：

```
NBLANG_TYPES=1 build/dbg/nblc.exe -c stage1/nblc.mud -I .
types: errors=0 nodes=4993 concrete=1972 full=1177 fn=191/473 exprs=26799 ...
```

自编译规模实测：26799 个表达式、1742 个绑定、429 个 lambda、473 个函数类型节点，
其中 **191 个（40%）函数类型完全具体**；mismatches 2258（大多是单态推断对
std 动态多态函数的正常保守退化，非错误）。

**性能护栏与解耦（v3.46 修正）**：T2a 单独**没有任何编译后优化**——它只是
"类型信息"的生产者，消费方是 T3。如果把 `typecheck.mud` 编进 nblc，默认
自编译要多编译 1000 行源码（0.176 → 0.205~0.217 s，约 48~49%；编译期 arena
峰值 139 → ~164 MB），而换来的运行时收益为零，这是不该付的代价。因此 T2a
已从默认编译器解耦：`nblc.mud` 不再 import typecheck，改为独立入口
`stage1/tc.mud`：

```sh
./build/mainline/nblc.exe stage1/tc.mud -I . -o build/tc.c
cc -std=c11 -O2 build/tc.c build/libnbrt.a -lm -o build/tc.exe
./build/tc.exe stage1/nblc.mud -I .      # 或任意 .mud
```

默认自编译回到 **0.173 s（CPython 46%）/ 峰值 RSS ~139 MB**；推断仍约 +25 ms
（`tc` 每次跑），只作为开发/分析工具存在。等 T3 真正消费类型并带来净收益后，
再把 `typecheck` 接回默认流水线、开 T2b 诊断（届时用 T3 的加速抵消成本）。

### 3.1 形状

- 位置：stage1 新增 pass（建议放 `stage1/typecheck.mud` 或扩展
  `modules.mud` 之后、`lower.mud` 之前）；输入是 `order`（按依赖排序的模块
  AST）；
- 算法：**约束求解**（不是完整 HM）：
  - 每个表达式/绑定/参数一个类型变量；
  - 自底向上收集约束：字面量、运算符重载表、`02` §3 原语表、`c_bind_*`
    角色、模块导出字段、`lmb` 形参使用、`return`/块值合并（并集）、
    `var` 赋值一致性、调用点实参与形参相容；
  - 函数：`lmb` 的类型 = `(T₁,…,Tₙ) -> R`；绑定递归用先建变量再求约束；
    跨模块按依赖顺序单向传播（std 在前），必要时补一轮不动点（相互递归的
    函数组）；
  - 未解出：字段/元素/参数类型未知 → `?`；函数未知 → `lmb`；
  - 输出：(a) 诊断（静态类型错误；先关掉，灰度）(b) 每个表达式/绑定的
    推断类型标注，供 T3 与逃逸分析使用。
- 模块可见性：std 也参与分析；`import("m").f` 的字段类型来自模块记录形状；
  record 可变字段要求 `p.x = v` 与字段类型一致。
- 无注解：全部靠约束；用户不需要写任何类型。

### 3.2 灰度与验收

1. **只推断不拒绝**（`--types` 调试开关）：对全部 140 用例 + std + 编译器
   自身跑一遍，输出“哪些绑定/参数解出了具体类型、哪些是 `?`”的统计；
   与现有运行期 panic 对照，确认没有矛盾（比如把 `allow` 的类型误判）；
2. 只用于优化：T3 先用推断结果做无风险的那几项（静态调用、已知形状字段
   偏移、局部量去装箱），每一项都拿 `compare.py` 逐字节 + golden 看形状；
3. 再开诊断：`var` 换类型、实参类型/元数不符、典型运算符误用等变成编译错误
   （新错误类别）。负例测试只对 `--nblc` 跑（stage0 冻结，仍按旧语义）；
   已有运行期 panic 用例分两类：标为"静态可判"的改成编译错误用例，其余保留。
   这一步会改 `01` §9 的 panic 表子集，按版本说明登记。

### 3.3 未决问题（实现时定）

- 混合数组/混合值的元素类型（用并集还是 `?`；建议并集，简单合并即可）；
- 数值绑定不做隐式转换（`var x = 1; x = 1.0` 是错误）——已写进
  `11-types.md` §2，实现时确认标准库/编译器源码都不依赖它（grep 已无）；
- 函数换绑的兼容性（同箭头；`?`/`lmb` 兜底）；
- `is`/`type_of`/`match` 是否做收窄（当前不做；以后可加）；
- 诊断消息格式（`type mismatch: …` 之类）与 `01` §8 风格对齐。

## 4. T3：用类型做优化（可选，视目标）

- 去装箱：推断为 `int`/`float` 的局部量、形参、返回值用裸 C 类型，槽位
  数组按类型专化（`int64_t slots[]`），省 `NbVal` 构造与 tag 检查；
- 静态调用：箭头类型的直接调用发射 `fn_N(...)` 直呼；当前只对
  `let f = c_bind_func(...)` 做了（v3.42）；
- 已知形状 record：字段偏移常量；非逃逸字面量放 C 栈（消除分配）；
- 这些与 `docs/memory-plan.md` §12 的编译期区域回收共用同一份逃逸分析；
  也直接服务性能目标（当前是 stage0/CPython 的 51%，下一步靠它们）。

## 5. 风险与纪律

- **推断错了 = 误拒绝合法程序**：灰度“只推断不拒”先跑全量；保守取并集/`?`；
- **静态形状改产物**：golden/IR diff 必须逐行 review；旧 API 兼容保证 stage0 与
  旧版编译器仍能链；fixpoint 容忍一次切换；种子重封；
- **两类语义并存期**：规范先行、编译器后行（见 `06-roadmap.md` §3.2），
  测试不依赖被禁止的写法（`scopes.mud` 已改）；stage0 冻结不动；
- **不要顺手改 ABI/运行时值表示**：`NbVal` 16 字节与 09 的确定性要求不变，
  形状化只改 record 内部表示（经 runtime API，生成代码只换调用）。

## 6. 本次规范改动清单（v3.43，规范先行）

- 新增 `spec/11-types.md`：类型、绑定固定类型、`lmb` 箭头类型与推断、
  重载表（对齐 `01` §5–§7.3）、record 结构形状、`c_bind_*` 类型、静态错误 vs
  运行期 panic、与优化的关系。
- `spec/00-syntax.md` §5：删"赋值可以换类型"，改为"绑定有类型（由初始化式
  推断），`var` 可写但不能换类型"；§6：`lmb` 绑定的类型是推断出的箭头类型，
  `var f` 换绑须类型兼容；§7：record 是结构形状，动态键用 `map`。
- `spec/01-semantics.md` §2：无静态检查 → 类型由推断得到（编译期已知不符
  报错、未知保留运行期 panic），指向 `11-types.md`；§3.2 同上改赋值类型规则；
  §3.3 补函数箭头类型；§8 补类型错误一条。
- `spec/guide.md`：record 是结构形状、无名义类型；动态键用 `map`。
- `spec/06-roadmap.md` §3.2：类型推断阶段说明（规范先行、灰度落地）。
- `spec/changelog.md`：v3.43 条目。
- `tests/cases/scopes.mud` + `.out`：去掉 `var` 换类型的演示（改为同类型改值），
  头部注释同步。
- `README.md`：规范清单/目录补 `11-types.md` 与 `docs/types-plan.md`，
  修订记录补 v3.43。

## v3.55 进展（T3 静态调用）

- lower 记录模块顶层 `let f = lmb` 的 `Entry.fn_id`，导出时建 `export_fn` 表；
  `__lower_call` 对同模块 Sym 与 `mod.f` 命中直接 `fn_<id>(NULL, argv, argc)`。
- 自编译 0.141→0.131 s，生成 C 1.56→1.39 MB，`nb_call` 调用点 2831→311，
  vs CPython 28–29%。局部 lambda / var 仍动态调用；后续可做去装箱与更多静态定址。

## v3.59 进展（T3 去装箱第一步）

- localized 函数顶层字面量初始化的 int/float 绑定改裸 C 类型
  （`int64_t`/`double`）；lower 值带 `ty`，裸整数 `+ - *`、比较、一元负、
  `if`/`while` 裸条件；跨 boxed 边界用 `nbx_unbox_i/f` / `nb_int`/`nb_float`。
- stage1 自编译：168 个裸局部、434 处裸运算；自编译耗时持平；20M 次整数
  while 探针 5.24→4.82 ms（-8%）；测试 140/136 全过。
- 待办：形参/返回值/跨函数去装箱、数组与调用边界特化（如 `nbx_at_i`）、
  用类型推断扩大去装箱绑定范围（当前仅字面量初始化）。
