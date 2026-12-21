# v4 编译器重写计划（草案）

当前 `stage1b` 是逐步静态化的过渡实现：`stage0`（Python）与 `stage1a`（旧动态）
冻结，`stage1b` 负责主线编译与 genesis seed 自举。此文档记录何时、如何把编译器
本身迁移到 v4 静态语法。

## 触发条件（满足后再重写）

1. **语言层定型**
   - 泛型类型参数（`vec<T>` / `map<K,V>` 的源码可静态实现，不再依赖动态回退）
   - 枚举 / 标签联合与 `match` 静态收窄（编译器 AST/IR 节点需要）
   - 错误处理约定确定（`Option` 或 `Result`）
2. **std/core 静态化**
   - `string` / `vec` / `map` / `io` / `fs` 通过 `--strict-std`
   - 核心模块去掉 `value` 角色与动态字段回退
3. **编译器可被 strict 检查**
   - `nblc --strict` 能对编译器源码给出可操作的迁移清单
4. **ABI/seed 契约稳定**
   - C ABI、runtime 布局、static-lib 与 seed 生成流程不再频繁变动

## 分阶段执行

1. **原地静态化 `stage1b`**
   - 为 Token / AST / 类型 / 模块信息定义静态 record 或枚举
   - 按 `lexer → parser → typecheck → lower → emit` 逐模块迁移
   - 每步保持 genesis seed 自编译 `cmp` 一致、golden/IR 快照可控
2. **建立 `stage2/` 平行实现**
   - 用 `stage1b` 编译 `stage2`，逐模块与旧实现对比生成 C/IR
   - 先迁 lexer/parser，再 typechecker/lower/emit
3. **自举切换**
   - `stage2` 自编译生成新 C seed
   - 通过 tests/run、tests/v4 与性能护栏（min/median ≤ 25% stage0）
   - 切换默认 bootstrap，冻结旧 `stage1b` 动态路径，逐步删除 Any/动态降级代码

## 当前状态（2026-12-20）

- v4 静态 API 已较完整：`Option`、`vec<T>`、`map<K,V>`、string/array 容器
  与查找/排序/裁剪/格式化、`fs` 文件读写删、`type` 标签谓词均可用；
- `--strict-std` 已通过 `gc/type/array/record`；`string/vec/map/option/io/fs`
  仍需泛型类型参数才能移除未解析类型变量；
- tests/run 140 项、tests/v4 176 项、stage0 基线 136 passed + 2 skipped；
  genesis seed 自编译 SAME:0；
- 距离重写的首要阻塞仍是：泛型类型参数、sum type/enum、std 全量 strict；
- stage2 已开始逐块补全具体类型注解：lower/typecheck 辅助函数、std/core/io
  与 fs 的读取/写入/行处理函数已静态化，`bootstrap_new.py` fixpoint 保持通过；
  `Option<T>` 构造分支与异构 AST 仍需 sum type/统一节点后才能标注。

## 不做的事

- 不在泛型与 sum type 落地前一次性重写整个编译器
- 不破坏现有性能护栏与 C seed 自举流程
