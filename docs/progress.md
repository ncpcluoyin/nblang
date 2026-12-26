# nblang 迁移进度快照

本文件记录迁移前的工程状态、已完成工作、验证结果、待办与重建方式。
迁移后先读本文件，再读 `docs/bootstrap.md`、`docs/syntax-freeze.md`、
`spec/guide.md`、`README.md` 与 `spec/changelog.md`。

## 0. 当前基线

- 分支：主线 `main`（本地提交，**未 push**）
- 最新语言与工具链里程碑（已并入 `main`）：
  - 统一 `let`（移除 `type`/`new`），原生 `trait[...]` / 泛型 `trait<T>` / 参数化 `impl<Target, ...>` / `record[...]` 静态派发
  - `flow<Ctx, E>[...]` 与纯链 `flow<Ctx>[...]` 工作流字面量（无需显式 `import`，自动提升纯步骤，支持 `pure_names`/`pure_len`/`pure_run_trace`）
  - `Flow<Ctx, E>` / `PureFlow<Ctx>` 泛型别名瘦身；`x |> flow<Ctx>[...]` 纯静态工作流零分配内联
  - `|>` 占位符 `-` 与 `__call` 隐式 `record -> fn` 转换；`<|` 容器写入 / Sink 运算符（`vec`、`set`、`Flow`/`PureFlow`、`io.Stream`、自定义 `Sink` trait）及 `std/core/sink.mud`
  - `for` 省略 `let`、左闭右开整数区间 `a..b[:step]`（负步长从 `b - 1` 倒走）、带下标迭代 `for i, x in expr`
  - 短 lambda 参数（可省略 `let`）与受限无标注 lambda 严格化；简写与批量 `import [...]` 语法糖（无新关键字 `as`）
  - `__join` 分支枚举变体类型变量统一，支持 `if`/`match` 内上下文推断 `result.ok`/`result.err`/`option.none`
  - `std/core/vec` 函数式组合子（`filter`/`fold`/`find`/`zip`/`take`/`skip`）；`main()` 返回 `int` 透传为进程退出码
  - 零依赖纯 Node.js LSP + VS Code 扩展 `editors/nblang-0.3.0.vsix`（高亮与自检已同步，修复 `set`/`null`/`Self` 尖括号类型高亮）
  - 验证：`tools/check_static.py` **747/747 (100.0%)**；fixpoint 自举 PASS（3,536,922 bytes）；全量 v4 回归 **349/349 PASS**（并补入 `vec_combinators`、`main_exit_code`）；`stage1b/seed/nblc.c` 已重封（3,536,922 bytes）。
- 旧版 VSIX `0.2.1` 已删除；当前跟踪 `editors/nblang-0.3.0.vsix`。

## 1. 编译链与目录

### 编译器阶段

```
stage0（Python，冻结锚点，只做兼容性参照）
  └─ 旧语法历史链
stage1b/seed/nblc.c（已提交的 C 种子）
  → stage1b/bin/nblc(.exe)
  → 编译 stage2/nblc.mud → stage2_b0
  → 自举 → stage2_b1
  → 再次自举 → stage2_b2（验证 self1.c == self2.c fixpoint）
  → copy 为 stage2/bin/nblc1(.exe)
```

- `stage0/`：冻结的 Python 初始实现，不是主开发目标。
- `stage1/`、`stage1a/`：历史过渡阶段。
- `stage1b/`：旧语法编译器 + 冻结 std；`stage1b/seed/nblc.c` 是追踪的
  C 种子；`stage1b/bin/` 是 ignored 构建物。
- `stage2/`：**当前主开发编译器**，源码为 nblang 新语法：
  - `stage2/nblc.mud`：入口/驱动/CLI；
  - `stage2/lexer.mud`、`parser.mud`、`ast.mud`、`modules.mud`；
  - `stage2/typecheck.mud`、`lower.mud`、`emit_c.mud`；
  - `stage2/std/core/`：新编译器自带 std。
- `runtime/`：C 运行时（`nbrt.h` 无注释且以 `#include` 开头，所有 `nb_*`
  必须在 `nbrt_*.c` 有实现，内部 helper 命名 `nbx_*`）。
- `tests/v4/run.py`：v4 静态语言回归；`tests/run.py`：旧版/通用回归；
  `tests/bootstrap_new.py`：stage2 自举并检查 fixpoint。
- `tools/check_static.py`：stage2 编译器源码静态覆盖率检查。
- `bootstrap.py`：只负责构建自举链；验证在 `tests/`。
- `build.py`：默认编译器优先级
  `build/bootstrap/nblc(.exe)` → `stage2/bin/nblc1(.exe)` →
  `stage2/bin/nblc(.exe)`。

## 2. v4 语言与已实现能力

### 2.1 定位

- **Go 风格的静态语言**：编译到 C + 运行时 GC，类 Rust 语法。
- **移除 Any/动态回退**；默认严格模式 `strict = 2`（入口 + 非 std + std
  模块全部检查）；`--loose` 退回旧松散检查。
- **GC 默认开启**：`NB_GC=0/off` 只是显式逃生口；benchmark 脚本不得默认
  关 GC。
- 类型集合 `<int,float>` 是有限类型集合，调用点做**单态化特化**；
  `cast` (`expr<T>`) 遵循 C 语义，越界/NaN 运行期 panic。
- 容器当前要求同质：`arr<T>`、`vec<T>`、`map<K,V>`、`Option<T>`、
  `Result<T,E>`；不支持异构容器。
- 语法冻结在 `docs/syntax-freeze.md`：冻结后只做兼容扩展或严重 bug 修复；
  std 新函数必须追加在文件末尾，保持已有 panic 行号。

### 2.2 类型系统与语法

- `record[field: Type, ...]`；结构前缀兼容统一。
- `Option<T>` 内建静态值类型（运行期 `record[has,value]`），与可空引用
  `T?` 不同；`T?` 仅引用类型。
- 可空收窄 `is null` / `is not null`；比较相关值要用 `is`（map.get 结果
  用 `!= null` 亦可且编译器源码中常用）。
- 枚举 `enum Name { Variant = tag { fields... } }`（标签整数 + 变体 record），
  `match` 支持标签匹配和严格穷尽性检查。
- 泛型类型别名、泛型 enum（含递归）、newtype（`type UserId = new int;`）
  与泛型 newtype；newtype 算术/一元/比较只允许同 newtype。
- 命名类型集合约束：`type Numeric = <int,float>;`，可用于
  `lmb<T:Numeric>`、泛型别名/enum/newtype 的参数约束。
- 显式泛型参数 `lmb<T, U: <int,float>>(...)`，调用点显式类型实参
  `f<int, str>(...)`。
- 语法糖（parser 层 desugar）：
  - UFCS：`x.f(args)` / `x.f<T>(args)` → `f(x,args)` / `f<T>(x,args)`；
  - `defer expr;`：块作用域 LIFO，return/break/continue 前执行；
  - `?` 错误传播：用于 `Result`/`Option` 注解函数（含返回类型别名）；
  - 管道：`x |> f` → `f(x)`，`x |> f(a)` → `f(x,a)`。
- `for` 支持 arr/str 原生迭代、map 键迭代（插入序）、vec 元素迭代。
- 其他已实现：模块顶层 globals、export（含类型名）、c_bind_* 静态 FFI、
  静态库输出、栈上非逃逸 record 分配（`stack_rec`）。

### 2.3 泛型单态化（当前核心工作线）

目标：定义一次泛型框架 → 定义时检查操作是否覆盖全部约束域 → 调用点推断
类型实参 → 全程序实例化闭包 → 生成具体单态函数；无运行时泛型擦除/
vtable/Any。

已实现机制：

- 基础单态化：
  - 显式有限标量约束（`<int,float>`）生成 per-instance 函数；
  - 无界显式泛型按调用点标量类型特化；
  - 单调用点特化；
  - 命名 concept/type-set 约束特化；
  - 复合类型调用点特化（`arr<..>`、`record[...]`、`Option<..>`、
    `fn(...) -> ...`、enum、newtype 等规范类型名）；
  - 显式类型实参 `f<int>()`（无参数也可特化）以及类型实参替换；
  - 局部类型标注替换（`let x<T>` 按实例标量拆箱）；
  - 从实参和期望返回类型推断泛型类型参数（`gids`）；
  - 符号化类型参数在模板/调用 key 中传递，支撑传递式特化；
  - 泛型实例闭包不动点传播（`tg:...:p:...`）；不收敛时报
    `generic instantiation does not converge`。
- 约束与诊断：
  - 泛型类型变量记录声明 bound；函数体若需要更窄约束则报
    `generic bound allows`；
  - 调用点递归检查 `required ⊆ actual`（穿过 arr/Option/可空/record/fn/enum），
    报 `type argument violates generic bound`；
  - 泛型类型声明使用处检查外层实参 bound；
  - 无法推断时报 `cannot infer generic type argument`；
  - 类型检查 hard diagnostic 去重 `__hard_seen`。
- 泛型函数值的上下文特化（同一个泛型函数符号在期望具体 `fn(...)->...`
  类型时生成实例并重绑定 closure）：
  - 函数实参（call args）与泛型高阶函数回调；
  - 跨模块 `m.make` 回调；
  - `let/var f<fn(...)> = make`、赋值、`return make`、尾表达式；
  - 记录字段赋值 `r.f = make`；
  - 记录/数组字面量字段/元素（let/var 注解、调用实参、尾返回、`return`、
    普通赋值右值）；
  - 函数别名/本地方法别名（UFCS 接收者）复制 `fn_specs`；
  - 泛型函数值作为另一个泛型函数参数继续传递（`vec.set` 更新实参类型）。
- 关键 key 约定（`auto_types`）：
  - `c:<mod>:<line>:<col>`：调用点观察到的实参类型；
  - `t:<mod>:<line>:<col>`：调用点显式/推断类型实参；
  - `tg:<fnkey>:...` 与 `tg:<fnkey>:p:...`：被调泛型函数观察/传播的
    类型实参；
  - `g:<mod>:<line>:<col>`：泛型 lambda 声明位置；
  - 旧 `<mod>:<line>:<col>`：无注解非泛型 lambda。
- Lower：
  - `__lt_params<map<str,str>>` 当前实例类型参数映射；
  - `__lt_subst(s)` 模板变量替换（自带字符串循环，不依赖
    `std/core/string.replace`）；
  - `__spec_make` / `__spec_pick` / `__spec_target` 选择/生成实例；
  - 值特化处生成
    `nb_closure_new((void *)<spec_fn>, ((NbClosure *)((<base>).u.p))->env, -1)`；
  - 别名传播 `fn_specs` 时跳过已被值特化的绑定。

本轮泛型提交序列（从旧到新）：

```
b5fb6da 按类型实参 key 统一特化
1f1a240 泛型类型声明使用处 bounds
c058b98 hard diagnostics 去重
152340e 无注解显式泛型特化
8c36d76 函数别名传播 specs
85d278b 本地方法别名 UFCS
90b697b 回调实参泛型函数值特化
2594d31 泛型高阶函数传递泛型回调
4e00d0c 跨模块泛型回调
7fc2fd0 带类型标注的泛型函数绑定
392626a 返回泛型函数值
537da29 赋值泛型函数值
c3db8d6 return 语句泛型函数值
0f04414 字段赋值泛型函数值
86fcce4 record/array 字面量泛型函数值
cba3f69 调用实参字面量泛型函数值
01ab176 尾表达式返回字面量泛型函数值
266a30b 赋值右值字面量泛型函数值
4f78dfa return 字面量泛型函数值
```

### 2.4 标准库（stage2/std/core，13 个模块）

`array, fs, gc, io, map, option, record, result, set, sort, string, type, vec`

重点 API 概览：

- `Result<T,E>`：`ok/err/is_ok/is_err/unwrap/expect/unwrap_err/
  unwrap_or/unwrap_or_else/map/map_err/and_then/or_else/or_with/
  map_or/map_or_else/to_option/from_option/to_array/contains/flatten`。
- `Option<T>`：`some/none/is_some/is_none/unwrap/unwrap_or/
  unwrap_or_else/map_or/map_or_else/map/filter/expect/and_then/or_else/
  or_with/xor/flatten/zip/to_array/contains`。
- `array`：`map_arr/filter/reduce/for_each/any/all/find_index` 等。
- `vec`：`from_arr/map_vec/filter_vec/reduce_vec/for_each_vec/any/all/
  find_index` 等。
- `map`：`new/from_arrays/put/put_if_absent/get/get_opt/get_or/has/
  remove/remove_opt/keys/values/len/is_empty/clear/clone/extend/
  map_values/filter_keys/for_each`；key 支持 int hash；`get` 返回可空。
- `set`：`new/add/has/remove/len/is_empty/keys/clear/clone/from_arr/
  union/intersect/difference/is_subset/is_superset/equals/filter/
  for_each/to_array`；支持泛型 `set<T>`。
- `sort`：`sorted_by/ints/strs/floats/sorted_vec`；`sorted_by` 为稳定
  自底向上归并排序。
- `string`：新增 `compare`（文件末尾）；`string.slice` 拷贝字节。
- `gc`：`enable/disable/limit/collect/on/live/count`；
  `gc.limit(0)` / `gc.disable()` 关闭，`gc.enable()` / `gc.limit(-1)` 开启。

### 2.5 GC 状态

- 默认：**开启**，conservative 非移动 stop-the-world mark-sweep。
- 特性：
  - 扫描 C 栈（`nb_stack_base` + setjmp 寄存器）、已注册 globals、arena
    conservative；不强求编译器发射 root table；
  - header 24B（`NbxGcHdr{next,size,mark,kind}`），payload inline；
  - 增量维护精确指针哈希表（open addressing；alloc 插入、sweep 删除时
    后移；负载触发 rehash）；
  - 自适应触发阈值默认 `max(64MB, live/2)`；`NB_GC=<bytes>` 固定阈值；
  - free-list 上限 16MB；空数组/空字符串共享静态不可变对象
    (`nbx_empty_arr` / `nbx_empty_str`)；
  - `NB_GC=0/off` 逃生；`NB_GC=stress` 压力测试；程序可
    `gc.limit(0)`/`gc.disable()`/`gc.enable()`。
- 已验证回收回归：`gc_default_reclaim`、`gc_cycle_reclaim`、
  `gc_large_objects`、`gc_modern_containers`、`gc_toggle`、
  `gc_disable_helper`。
- 性能记录（默认 GC，自编译 `stage2/nblc.mud --release`）：
  - 早期 ~7.0s / 488MB → 经 7 轮 GC 优化到 ~1.42s / 313MB
    （`1fa091f` 附近）；`NB_GC=0` 对照约 0.46s / 819MB；
  - `d6250d0` 基线（Sticky-Mark 两代分代 GC + 写屏障 + 64 KB 对齐 O(1) 页表 + 空 slab 归还 OS + slab 线性 sweep + `vec` 几何扩容 + `map.new` 延迟 `slots` + 嵌套块去装箱/`stack_rec` + `string.format`/`string.join` 栈数组 + `Option`/`Result` 内联与栈分配 + `fn_N_raw` 拆箱参数与标量返回值 ABI）：
    - 默认 GC 自编译：**0.733s**（runs: `0.731, 0.740, 0.733`，较最初 2.20–2.32s 基线提速 **>3.0×**），峰值 WS **266.4 MB**（比最初基线低 **104 MB**），STW 合计 **174 ms**（mark 110 ms + sweep 64 ms，21 次 minor 仅 1–4 ms + 2 次 major，较最初 1,078 ms 压缩 **6.2×**）；
    - `NB_GC=0` 对照：**0.466s**（最快 **0.458s**）/ **463.4 MB**（`vec` 几何扩容蒸发了 **~432 MB** 垃圾，默认 GC 已压至 GC-off 的 **~1.57×**）；
    - 20 万次循环 soak 探针（`NB_GC=16m`）：7 次 GC 每次稳定回收 ~20.4 万对象（`mark=0ms, sweep=2–3ms`），活对象数稳定在 ~275 无漂移；
  - **25% guardrail 尚未达成**（默认 GC 约仍为 GC-off 的 2.2x 慢），属于
    后续优化项；禁止用默认关 GC 掩盖性能。
- 已知缺口：pre-GC arena 对象 pinned；无 finalizer/弱引用/线程/增量/
  分代/压缩；`--lib` 静态库模式未设置 stack base；长跑 RSS 平台期还未做
  正式测试。

### 2.6 已实现语法/std 回归

v4 回归总数：**332**（`tests/v4/run.py`，HEAD 验证）。
通用/旧版回归：**140**（`tests/run.py --nblc stage2/bin/nblc1.exe`）。
静态覆盖率：**712/712（100%）**（`tools/check_static.py`）。
自举 fixpoint：**PASS，3,220,463 bytes**（`tests/bootstrap_new.py`）。

回归覆盖亮点：

- 语法/类型：`enum_match`、`bad_enum_match_exhaustive`、`newtype_*`、
  `recursive_alias`、`recursive_generic_enum`、`recursive_generic_alias`、
  `concept_type_set`、`bad_concept_type_set`、`type_alias`、`export_type`。
- 糖：`ufcs_method`、`ufcs_generic`、`defer_scope`、`bad_defer_outside`、
  `try_operator`、`try_alias`、`pipe_operator`、`generic_local_method_alias`。
- 泛型/单态化：`generic_scalar_specialize`、
  `generic_inferred_scalar_specialize`、`generic_single_call_specialize`、
  `generic_concept_specialize`、`generic_composite_specialize`、
  `generic_explicit_typearg_specialize`、`generic_transitive_specialize`、
  `generic_spec_closure`、`generic_call_bound_propagation`、
  `bad_generic_bound_op`、`bad_generic_nonconverge`、
  `bad_generic_infer_ambiguous`、以及一批 `generic_*callback*` /
  `generic_literal_callbacks` / `generic_call_literal_callbacks` /
  `generic_assign_literal_callback` / `generic_return_literal_callback` 等。
- GC：上述 `gc_*` 回归。
- 编辑器：`editors/vscode/tests/check.py` 静态自检与高亮抽查通过。

### 2.7 VS Code 扩展

- 当前版本 `0.2.2`，跟踪文件：
  - `editors/nblang-0.2.2.vsix`
  - `editors/vscode/` 源码（package.json、syntaxes、samples、tests/check.py）
- 0.2.2 新增高亮：`type` / `enum` / `new` / `defer`、`Result`、
  大写泛型/用户类型名、`lmb<T:Numeric>`、类型集合 `<int, float>`、
  `|>`、`type Name` / `enum Name` 类型名。
- 只做词法高亮，无 LSP；`tests/check.py` 优先用 stage2 编译器解析示例。
- 安装：
  `code --install-extension editors/nblang-0.2.2.vsix`
  或复制 `editors/vscode/` 到扩展目录并命名为 `nblang.nblang-0.2.2`。

## 3. 待办 / 下一步

1. **泛型运行时去擦除/容器布局特化**（未做）：
   目前泛型函数已经单态化（标量拆箱 + 类型参数替换），但运行期值/容器
   仍是统一 `NbVal`，`arr<T>`/record/`Option<T>` 共享运行期形状；需要
   决定是否做 per-instance 容器布局/字段偏移特化。
2. **性能 guardrail**：
   默认 GC 自编译性能需继续优化到 ≤ 25% stage0 基线（历史 guardrail），
   同时保持 GC 默认开启；优先看 sweep 成本、编译器临时对象/数组、
   GC 触发与对象分配模式。需要在新 HEAD 重测 baseline。
3. 抽象层（traits/methods/impl、associated types、operator protocol、
   `dyn Trait`）整体未实现；UFCS 仅为语法糖，不是 trait 方法解析。
4. `nd<T>` / shape-aware collection algebra 作为潜在语言特色方向被用户
   暂缓，未做。
5. stage1b 旧语法 std 保持冻结（只为旧 `tests/run.py` 兼容）；只修硬 bug。
6. 更多泛型边界/诊断完善：
   - 泛型 newtype 在 `__check_required` 中的递归边界检查仍需确认；
   - 复合泛型函数值上下文可按需继续补齐（目前主要路径已覆盖）。
7. GC 长跑/大对象/压力测试与静态库模式 root 处理。
8. LSP/补全/诊断/格式化（目前仅 VS Code 语法高亮扩展）。

## 4. 迁移后重建与验证

### 环境

- 原开发环境：Windows + MSYS/git-bash + MinGW gcc/clang，
  `python3`；编译器产物 `.exe`；仓库路径原为 `D:/codes/nblang`。
- 传入：`python3`、C 编译器（`gcc`/`clang`）、`git`、可选 Node/vsce
  （仅重新打包 VS Code 扩展时需要）。
- 远端：`origin git@github.com:ncpcluoyin/nblang.git`；历史约定 **不 push**。
- `.gitattributes` 保持 LF；Python 脚本用 `io.open(..., newline='')`
  写 LF。

### 清理后重建

```sh
# 1) 构建 stage2 编译器（stage1b C seed -> stage1b_seed -> stage2 b0/b1）
python3 tests/bootstrap_new.py
# 产物：stage2/bin/nblc1.exe（+ stage1b/bin/nblc.exe 若流程需要）

# 2) （可选）构建默认 bootstrap 编译器
python3 bootstrap.py --no-bench
# 产物：build/bootstrap/nblc.exe

# 3) 通用编译入口
python3 build.py some.mud -o some.exe --run
# 或指定编译器
python3 build.py some.mud --nblc stage2/bin/nblc1.exe -o some.exe --run
```

### 回归命令

```sh
python3 tests/bootstrap_new.py
python3 tests/v4/run.py stage2/bin/nblc1.exe
python3 tests/run.py --nblc stage2/bin/nblc1.exe
python3 tools/check_static.py
python3 editors/vscode/tests/check.py
```

注意：

- `tests/run.py` 会自动给 stage2 传 `--loose`；v4 回归走 stage2 默认
  strict=2。
- `tests/v4/run.py` 自带 stage2 std 路径发现；`tests/run.py` 的 STD_DIR
  发现刻意未改成 stage2。
- 任何对 `runtime/nbrt.h` 文本的改动都必须重新生成/封装
  `stage1b/seed/nblc.c` 并刷新 golden（`modules.c`、`shapes.c`），因为
  `nbrt.h` 是运行时契约的一部分。
- 若改 codegen/compiler/std/runtime，提交前按批处理流程：
  实现 → bootstrap → 全量回归 → 必要时 golden 更新
  （`tests/run.py --update -k basic|control|modules|shapes`）→
  必要时重新封 seed（要求 `SAME:0`）→ changelog/README 更新 → commit。
- 编译器默认 strict = 2；`--strict`/`--strict-std`/`--loose` 为隐藏选项，
  不改 `-h` 输出。

## 5. 开发约束与踩坑清单

- **禁止默认关闭 GC**；benchmark/perf 脚本继承默认 GC；仅显式
  `NB_GC=0` 才能做 GC-off 对照。
- stage2 默认 `strict = 2`；std 也要通过 strict；hard 诊断需去重。
- `record`、`type`、`enum`、`defer` 等是保留字；无 `++`/`--`，写
  `i = i + 1`。
- nblang 源码中引用比较用 `is null` / `is not null` / `is`；对
  `map.get(...)` 结果优先 `!= null`（`is not null` 在某些路径触发
  `panic: is needs reference values`）。
- `>>` 嵌套泛型类型由 parser 的 `__scan_type`/`__scan_cursor` 拆分；
  修改类型扫描要保留 `half` 标记逻辑。
- 泛型函数体递归/嵌套泛型调用必须分派到具体单态实例，symbol 类型模板
  `T` 必须在实例中替换；实例化闭包不得静默截断。
- 低层 `lower` 中 `vec` 不能用 `array.len` 当长度（最近修过
  `stack_rec` 字段循环）；`vec.get/set` 用 `vec.*`。
- `stage1b` 的 std/API 冻结，新增功能只做 `stage2/`；std 新函数追加到
  文件末尾。
- 提交用：
  `git -c user.name=nblang -c user.email=nblang@local commit ...`
- 临时调试 probe 统一放 `build/`（ignored），不要提交；seed 编译时
  不能把调试补丁带进去。
- 当前工作树在本次清理后应保持干净（除本文件与本次 docs 提交外）。
