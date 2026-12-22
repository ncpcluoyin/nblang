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
- `--strict-std` 下 `std/core` **全部 10 个模块**在 stage2 编译器下通过
  （`array/fs/gc/io/map/option/record/string/type/vec`）；
  `vec`/`map`/`option` 通过隐式泛型类型变量（大写类型名映射为模块级 poly
  类型变量，擦除到既有运行时 NbVal 表示）与 Option 运行时 record 兼容/
  `.has`/`.value` 静态访问改写为全静态标注，不再依赖动态回退；
- tests/run 140 项、tests/v4 302 项（stage1b 213 + stage2 专属 89：strict-std 干净模块、nullable narrowing、收窄作用域回归、enum 正反各测试、compiler_strict 全编译器严格检查、默认 strict 正反测试、显式泛型与约束正反测试、显式调用类型实参正反测试、类型别名与泛型类型别名/泛型枚举/递归泛型枚举与递归泛型别名/newtype 与泛型 newtype/泛型类型参数约束/递归非泛型别名测试、类型导出正反测试、泛型 Result 标准库/组合子测试、newtype 运算正反测试、Result or 组合子测试、命名类型集约束正反测试、Result unwrap/expect 与 Option 互转与 map_or 测试、枚举 match 穷尽性正反测试、UFCS 方法糖测试、defer 作用域糖测试、`?` 错误传播正反测试、泛型 UFCS 测试、管道运算符测试、GC 默认回收测试、语法冻结冒烟/保留字测试、GC 环回收测试、map/vec for 迭代测试、sort 模块测试、string.compare/sort.strs 测试、GC 大对象回收测试、set 模块测试、显式泛型标量特化/推导标量特化/单调用特化测试、集合代数/float 排序/泛型 set/归并排序测试、Result 组合子测试、map int 哈希测试、array/vec 函数式辅助测试、命名 concept 泛型特化测试、GC 现代容器测试、any/all 谓词测试、set 关系测试、`?` 类型别名测试、str 标量特化测试、find_index 测试、map/set 函数式辅助测试、vec.from_arr/map.from_arrays 测试、gc.limit 开关/gc.disable 测试、sorted_vec/set.to_array 测试；stage2 全 std/core strict 通过）；stage2 编译器默认严格检查（含 std 模块，strict=2），`--loose` 为隐藏宽松兼容开关；
  stage0 基线 136 passed + 2 skipped；genesis seed 自编译 SAME:0（emit_c 完成后已复核）；
- stage2 静态化进展：
  - `diag` / `lexer` / `typecheck` 全部函数已补齐参数/返回注解；
    stage2 Token 的 `kind` 字段已内部整数化（`-tokens` 输出名字保持不变）；
    AST 节点的 `k` 字段也改为 `ast.mud` 的整数枚举（`-ast` 输出名字保持
    不变）；
    typecheck 所有 `st` 与 `ctx` 参数使用完整 State / Ctx record 类型；
    typecheck 内部类型节点 `Node.kind` 也改为整数编码（K_VAR..K_NULLABLE，
    诊断统一经 `__tk_name` 还原名字）；
  - `lower` 全部函数已完成参数/返回注解，所有 `st` 参数使用完整 Lowerer
    record、所有 `ctx` 参数使用完整 FnCtx record；Entry / Frame、lookup 非空
    Entry、shape / imp / fn_specs 非空化、FFI glue、lambda 统一返回等均已完成；
    `module` 元数据已拆为 module_name/file_id/exports + 单独传 stmts；
  - `nblc` 与 `modules`（含 Module/Graph 记录、resolve_module 哨兵、visit/dfs
    扫描闭包）所有实际函数已完成注解；`tc` 驱动入口也已静态化；
  - `emit_c` 模块所有函数已完成注解：导出 lambda 的 AST 访问集中到未标注
    helper `__emit_typed_export`，`generate_c` 的 Module/Mod/返回 record 类型
    完整标注；lower 的 init 记录与 Fn 记录字段形状统一，去掉 wrapper；
  - 剩余未注解仅剩 `parser`（11 项：异构 AST 节点构造器与表达式/语句解析
    链）与 `emit_c.__emit_typed_export`（1 项）；parser 受异构 AST 节点/递归
    字段阻塞，需统一节点表示继续；
  - `std/core/fs`、`string`、`io` 已无未标注函数（`to_string` 使用有限类型
    集合 `<int,float,str,null>` 参数，`read_byte` 返回 `<int,null>`）；`vec` / `map` / `option` 剩余函数依赖
    泛型类型参数；
  - stage2 编译器编译 stage1b 源码耗时相对 stage1b 约 min/median 97–99%；
  - `tools/check_static.py` 统计当前 stage2 注解覆盖率 **646/646 (100%)**；
    对非设计性遗漏返回非零（v4.62 新增 lower 静态 escape walker helper）；
- 已修复 lower 表达式语句丢弃有副作用原子表达式的问题（如裸 `to_int(x)`/
  cast 语句原先不生成求值导致 panic 丢失），stage1b/stage2 lower 同步并重新
  封存 seed；
- stage2 parser/emit_c 全部函数已完成静态标注：record 兼容性/统一支持
  前缀子类型（较短 record 形状与同前缀较长形状兼容），使 parser 表达式
  链与语句函数以 `record[k:int]` 宽节点类型返回、具体节点前缀兼容；
  异构 AST 字段访问通过动态 `nb_field`/`nb_set_field` helper 集中；
- stage2 已实现标签联合 `enum`（带显式整数 tag 的记录变体、隐式 `k` 字段、
  record 字面量构造、`.k == 常量` / `!=` 与 and/or 分支收窄、无 else 早退
  补集收窄）；stage1b 已同步 enum 解析/类型检查/收窄与 nullable 收窄，
  并重新封存 seed；stage2/ast.mud 定义递归 `NodeType`/`Node` AST 枚举
  （变体字段使用 Node/NodeType 递归类型，类型检查器 enum 注册先占位再
  回填以支持递归）；
- 编译器 AST 迁移第一批：
  - `stage2/parser.mud` 的解析函数/构造器改用 `Node`/`NodeType`/`Node?`
    返回与参数类型，移除动态 `nb_field`/`nb_set_field` helper（`__parse_unary`
    负号折叠与 match pattern 字段改为静态收窄/字段访问）；parser 全部
    函数参数已标注并通过 stage2 `--strict`；
  - `stage2/modules.mud` 用静态递归 `__walk_node`/`__walk_arr` 遍历 Node
    枚举替换 `rec.keys/type.type_of/rec.field` 反射 walker，validate_module
    参数使用完整 Module record，删除 rec/type 依赖；modules 通过 `--strict`；
  - `stage2/emit_c.mud` 的 `__emit_typed_export` 改用静态 Node 枚举收窄
    （nullable narrowing + `.k == K_LAMBDA` 嵌套收窄），移除动态 helper；
    order 参数标注 Module 数组；emit_c 通过 `--strict`；
  - `stage2/nblc.mud` / `emit_c` / `modules` 的 Module.ast statements 字段
    改为 `arr<Node>`；bootstrap_new PASS（2,680,393 bytes）；tests/run 140、
    v4 220/213 通过；check_static 646/646 (100%)；
- 编译器 strict 迁移完成（v4.62）：
  - `stage2/lower.mud`：所有 AST/Type/参数记录参数补齐精确标注（Node 枚举
    变体记录、NodeType、Frame/FnCtx/Lowerer、Module 数组），分派改用直接
    `node.k == ast.K_*` 触发标签收窄；`__scan_escape` 反射遍历替换为静态
    Node 递归遍历；删除 `std/core/record`/`type` 依赖；lower 通过 `--strict`；
  - `stage2/typecheck.mud`：AST helper/表达式分派/语义函数参数补齐
    Node/NodeType/变体记录/Ctx/Module 类型，分派直接收窄；诊断 helper 使用
    泛型类型参数或前缀 record；nullable 字段绑定局部变量后收窄；删除动态
    `nb_field` helper；typecheck 通过 `--strict`；
  - stage2 编译器全部模块（nblc/lexer/parser/ast/typecheck/lower/modules/
    emit_c/diag）在 `--strict` 下通过：`nblc stage2/nblc.mud -I stage2
    --strict -c` rc=0；编译器源码不再含 `rec.field/rec.keys/type.type_of`
    或 `c_bind_func("nb_field"/"nb_set_field")` 动态调用；check_static
    **646/646 (100%)**；
  - bootstrap_new PASS（2,621,679 bytes）；tests/run 140、v4 220/213 通过；
- 距离完整 v4 静态语言的首要阻塞仍是：显式泛型体系的后续能力（单态化代码生成、可见性、trait/protocol），以及 newtype/可见性与 trait/protocol 抽象；
  显式泛型 lambda 参数+调用点新鲜实例化已在 v4.65 完成第一步；
  stage2 typecheck 已支持 `if r is null { return/break/continue ... }; r.a` 与
  `if r is null { ... } else { r.a }` 的可空引用流敏感类型收窄
  （stage1b 冻结，不再同步该特性）。

## 不做的事

- 不在泛型与 sum type 落地前一次性重写整个编译器
- 不破坏现有性能护栏与 C seed 自举流程
