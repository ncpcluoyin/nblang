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

## 当前状态（2026-12-21）

- v4 静态 API 已较完整：`Option`、`vec<T>`、`map<K,V>`、string/array 容器
  与查找/排序/裁剪/格式化、`fs` 文件读写删、`type` 标签谓词均可用；
- `--strict-std` 已通过 `gc/type/array/record`；`string/vec/map/option/io/fs`
  仍需泛型类型参数才能移除未解析类型变量；
- tests/run 140 项、tests/v4 177 项（stage2 编译器同样通过全部 177 项）、
  stage0 基线 136 passed + 2 skipped；genesis seed 自编译 SAME:0；
- stage2 静态化进展：
  - `diag` / `lexer` / `typecheck` 全部函数已补齐参数/返回注解；
    typecheck 所有 `st` 与 `ctx` 参数使用完整 State / Ctx record 类型；
  - `lower` 全部函数已完成参数/返回注解，所有 `st` 参数使用完整 Lowerer
    record、所有 `ctx` 参数使用完整 FnCtx record；Entry / Frame、lookup 非空
    Entry、shape / imp / fn_specs 非空化、FFI glue、lambda 统一返回等均已完成；
    `module` 元数据已拆为 module_name/file_id/exports + 单独传 stmts；
  - `modules` 的校验/顶层扫描辅助已标注；`parser` 剩余 68 项与 AST 节点
    异构（表达式/语句构造函数、`generate_c`、`run_frontend`）有关；
  - `std/core/fs` 已无未标注函数；`string` 仅剩 `to_string` / `format`，
    `io` 仅剩 `read_byte` / `say` / `print` 等动态签名；`vec` / `map` /
    `option` 剩余函数依赖泛型类型参数；
  - stage2 编译器编译 stage1b 源码耗时与 stage1b 基本持平（min/median
    约 99%/98%）；
- 距离重写的首要阻塞仍是：泛型类型参数、sum type/enum、std 全量 strict，
  以及 AST 统一节点表示（解锁 parser/lower/emit_c 剩余注解）。

## 不做的事

- 不在泛型与 sum type 落地前一次性重写整个编译器
- 不破坏现有性能护栏与 C seed 自举流程
