## feat: stage2 默认严格检查覆盖 std

- `stage2/nblc.mud`: 默认 `strict = 2`，对所有模块（含 `std/`）默认做严格类型
  检查；`--strict` 也置 2，`--loose` 置 0；`-h` 输出不变；
- 验证：bootstrap_new PASS fixpoint（2,654,989 bytes）；tests/run 140、
  tests/v4 stage2 225（stage1b 213）；compiler_strict / strict_std_stage2_clean
  通过；check_static 649/649。

## feat: stage2 显式泛型参数第一版

- `stage2/ast.mud`: `Node.Lambda` 新增 `generics: arr<str>` 字段；
- `stage2/parser.mud`: 支持 `lmb<T, U>(...)` 显式泛型参数列表（必须在
  参数列表之前），`__looks_like_generic_params` / `__parse_generic_params`；
  函数体解析/格式化保持无泛型时 `lmb (` 原输出；`generics` 传入 `__lambda`；
- `stage2/typecheck.mud`:
  - 新增 `__tparam_cache` / `__tparam_active` / `__fn_generics` 全局映射；
  - 按 lambda 位置作用域为显式泛型参数创建独立 poly 类型变量，
    `__ann_type_base` 优先解析活动中的泛型作用域，避免模块级隐式缓存碰撞；
  - `__make_sig` 注册显式泛型签名映射；`__lambda` 在函数体检查期间压入作用域；
  - `__call` 对显式泛型函数做调用点实例化：`__subst_type` 递归替换
    参数/返回类型中的泛型变量为新鲜变量，并复制泛型变量上的 mask 约束，
    从而拒绝 `id("s")` 绑定到 `int`、`plus("s")` 等约束失配；
  - lambda 约束由函数体操作推导到类型变量 mask，调用点检查该约束；
- `stage2/lower.mud`: lambda 记录注解同步 `generics` 字段（运行时仍擦除）；
- `tests/v4/run.py`: stage2 专属 `explicit_generics`、
  `bad_explicit_generic_arg`、`bad_explicit_generic_op`；v4 225
  （stage1b 213 + stage2 12）；
- bootstrap_new PASS fixpoint（2,654,989 bytes）；tests/run 140；
  compiler_strict 通过；check_static 649/649。

## feat: stage2 默认严格静态检查与 --loose 回退

- `stage2/nblc.mud`: 默认 `strict = 1`，非 std 模块默认执行严格模块检查；
  新增隐藏 `--loose`（`strict = 0`）供 legacy/显式宽松兼容；
  `--strict`/`--strict-std` 语义不变；
- `stage2/typecheck.mud`: 修复严格未解析误报：
  - option 分支的 `var et/ae/be = __var(st)` 不再在 `K_OPTION` 路径创建
    孤立类型变量，只在非法回退分支创建；
  - `__for` 的元素类型变量只在非 arr/str 回退时创建；
  - `option.flatten` 对未解析内层返回 `Option<n.a>`，避免新增孤立 var；
  - 有限类型集 poly 操作数的算术运算返回 poly 类型本身，避免
    `lmb(let a<int,float>, ...){ a + b }` 在严格模式报 unresolved；
- `tests/run.py`: stage2 legacy 套件调用显式追加 `--loose`，保持旧宽松语义；
- `tests/v4/run.py`: option_combinators 补 lambda 标注；stage2 专属新增
  `default_strict_bad`（不传 --strict 仍拒绝非法条件）和
  `default_strict_loose`（--loose 可通过）；v4 222（stage1b 213）；
- `tests/bootstrap_new.py`: PASS fixpoint（2,624,136 bytes）；
  tests/run 140、v4 stage2 222/stage1b 213；check_static 646/646。

## test: 新增 compiler_strict 全编译器严格检查回归

- `tests/v4/run.py`（stage2 专属块）：新增 `compiler_strict`，使用被测
  stage2 编译器编译 `stage2/nblc.mud` 全源码并传 `--strict -c`，要求 rc=0；
  锁定 stage2 编译器无 strict mismatch/unresolved / 无动态字段回退；
- v4 219 → 220（stage1b 213 + stage2 专属 7）；docs 计数同步。

## refactor: stage2 编译器全模块 strict 静态检查通过

- `stage2/typecheck.mud`: AST/Type/State/Ctx/Module 参数精确标注，`__expr`/
  `__stmt`/`__bind_type` 直接 `node.k` 分派收窄；模块调用 helper 统一
  `__module_call_name`；nullable 字段/标注绑定局部后收窄；诊断 helper 使用
  泛型参数或前缀 record；删除 `__field_dyn`；
- `stage2/lower.mud`: AST/Type/Frame/FnCtx/Lowerer/Module 参数完整标注，
  分派直接收窄；`__scan_escape` 改为 Node 枚举静态递归（新增
  `__scan_escape_list`）；移除 `record`/`type` std 依赖；
- `stage2/typecheck.mud` + `stage1b/typecheck.mud`: enum↔broad record 兼容
  扩展为“所有变体均兼容前缀 record”或“变体唯一匹配”，支持 Node 传入
  通用诊断/结构 helper；
- `stage2/nblc.mud -I stage2 --strict -c` rc=0，编译器无动态字段/反射调用；
  check_static 646/646 (100%)；bootstrap_new PASS（2,621,679 bytes）；
  stage1b SAME:0；tests/run 140、v4 219/213 通过。

## refactor: AST Node 枚举与 parser/modules/emit_c 严格静态化

- `stage2/ast.mud`: 声明递归 `NodeType` 与 `Node` 枚举（各变体字段改用
  Node/NodeType/Block 记录/辅助记录；EnumDecl 变体）；
- `stage2/typecheck.mud` + `stage1b/typecheck.mud`: enum 注册先创建占位
  节点并缓存别名，再解析变体字段并回填 xs/ys（支持递归 enum）；enum↔enum
  compat 接受任一方向变体子集；nullable 收窄同步到 stage1b；
- `stage2/parser.mud`: 全部解析函数/构造器/format 函数参数标注为
  Node/NodeType/Node?/辅助记录类型；移除动态 nb_field/nb_set_field；
  `__check_assign_target` 静态收窄遍历；format 直接按 node.k/stmt.k 收窄；
  parser 通过 stage1b/stage2 `--strict`；
- `stage2/modules.mud`: 静态 `__walk_node`/`__walk_arr` 按 Node 枚举递归
  遍历替代反射 walker；validate_module 参数完整 Module record；删除
  rec/type 依赖；modules 通过 `--strict`；
- `stage2/emit_c.mud`: `__emit_typed_export` 使用 Node 枚举嵌套收窄，
  order 参数标注 Module 数组，移除动态 helper；emit_c 通过 `--strict`；
- `stage2/nblc.mud` / `emit_c.mud` / `modules.mud`: Module.ast statements
  字段改为 `arr<Node>`；
- bootstrap_new PASS（2,680,393 bytes）；stage1b seed 重新封存 SAME:0；
  check_static 644/644 (100%)；tests/run 140、v4 219/213 通过。

## feat: stage1b 同步 enum 支持

- `stage1b/parser.mud`: `enum` 顶层声明与 `__parse_enum`（显式/默认整数 tag；
  token 值字段为 `value`），生成 `k: "EnumDecl"` AST 节点并支持格式化；
- `stage1b/lower.mud`: 忽略 `EnumDecl` 顶层声明；
- `stage1b/typecheck.mud`: 新增 `__alias_cache`/`__const_cache`、enum 注册/
  常量标签解析/精确形状匹配/并集，兼容/统一/join/field 支持 `"enum"`，
  `__record` 记录常量 tag，`__if` 新增字符串 AST kind 适配的标签收窄与
  早退补集；新增 `__set_var_type`/`__restore_var_type`；
- stage1b seed 重新封存 SAME:0；bootstrap_new PASS（2,680,142 bytes）；
  stage1b enum 示例运行通过；tests/run stage1b 140、v4 stage1b 213 通过；
  spec/12-v4-static.md 与 rewrite-plan 状态更新。

## feat: stage2 标签联合 enum 与标签收窄

- `stage2/ast.mud`: 新增 `K_ENUM_DECL = 40` 与 `kind_name`/export；
- `stage2/parser.mud`: `enum` 关键字与顶层 `__parse_enum`（显式/默认整数 tag、
  变体字段类型列表），生成 `K_ENUM_DECL` AST 节点，`-ast` 格式化支持；
- `stage2/lower.mud`: 顶层 `K_ENUM_DECL` 不生成代码；
- `stage2/typecheck.mud`: 新增 `K_ENUM` 类型节点与模块级 `__alias_cache` /
  `__const_cache`；`__register_enum` 在模块预扫描中注册变体 record 形状
  （隐式 `k: int` 首字段、常量 tag 存入 record Node.a）；`__const_int`
  解析整数字面量与模块级常量（如 `ast.K_*`）；`__compat`/`__unify_d`/
  `__join` 支持 enum↔record 兼容、变体精确形状匹配与 enum 子集联合；
  `__field` 支持并集共有字段；`__record` 记录常量 tag；`__if` 新增标签
  收窄（`==`/`!=`/`and`/`or`，无 else 早退补集写回）；`__stmt` 忽略 enum
  声明；
- `tests/v4/run.py`: stage2 专属 `enum_tag_narrow`、`bad_enum_field`、
  `bad_enum_ctor_mismatch`；v4 216 → 219（stage1b 213），tests/run 140；
- bootstrap_new PASS（2,680,142 bytes）；check_static 643/643 (100%)；
  spec/12-v4-static.md 记录语法/语义；stage1b 暂未同步（源码尚未使用 enum）。

## refactor: stage2 parser/emit_c 全静态标注，覆盖率达到 100%

- `stage2/typecheck.mud` + `stage1b/typecheck.mud`: record 兼容/统一改为
  前缀子类型 —— record 与同字段前缀的更长 record 兼容，统一结果为较短
  形状（字段逐一按位置检查/统一）；用于允许具体 AST 节点赋给宽
  `record[k:int]` 绑定与返回值；
- `stage2/parser.mud`: 表达式/语句/模式链 11 个函数全部标注（`__parse_*`
  返回 `record[k:int]` 或 `record[k:int]?`，`__parse_binary_level` 的
  sub 参数为 `fn(ParserState) -> record[k:int]`）；一元负号折叠与 match
  pattern 的异构字段改用动态 `nb_field`/`nb_set_field` helper；错误尾
  分支补足返回值；
- `stage2/emit_c.mud`: `__emit_typed_export` 全部参数标注（module/lowered
  record 精确形状、`clen<str>`），AST 字段通过动态 `nb_field` 访问，
  `is null`/`is not null` 用于动态引用字段；
- `tools/check_static.py`: **633/633 (100%)**；bootstrap_new PASS（2,578,882
  bytes）；stage1b seed 重新封存 SAME:0；tests/run 140、v4 216/213 通过。

## refactor: stage2 std/core 全静态化（隐式泛型类型变量）

- `stage2/parser.mud` + `stage1b/parser.mud`: 类型语法接受大写泛型类型名
  （T/K/V/U...），lookahead `__scan_type` 同步；
- `stage2/typecheck.mud`: 新增模块级隐式泛型变量缓存（未知大写类型名 ->
  poly 类型变量）；`__unify_d` 将 poly 变体视作刚性泛型不绑定（兼容普通
  var/具体类型绑定）；`__join` 支持 Option 与运行时 record 形状及 var 分支；
  `__field` 支持 Option `.has/.value`；`__compat`/`__unify_d` 支持 Option 与
  `record[has]` / `record[has,value]` 兼容；checks 跳过 poly 类型未解析；
- `stage1b/typecheck.mud`: 同步上述最小泛型变量缓存、Option compat/field/
  join 支持，保证 stage1b 可自举 stage2 全静态 std；
- `stage2/std/core/option.mud`: 20 个函数全部标注 Option<T>/fn(...)/T/U；
- `stage2/std/core/vec.mud`: 40 个函数全部标注 vec<T>/arr<T>/Option<T>/T；
- `stage2/std/core/map.mud`: 22 个函数全部标注 map<str,T>/arr/...；
- stage2 `--strict-std` 下 std/core 全部 10 个模块通过；`stage1b/std` 保持
  冻结旧动态实现（legacy tests/run 兼容）；
- `tests/v4/run.py`: strict_std_vec 对不同编译器分别断言 stage2 rc0 /
  stage1b 仍 unresolved，stage2-only strict clean 覆盖全部 std 模块；
- 注解覆盖率 536/630 → 621/633（98.1%，仅剩 parser 11 + emit_c 1）；
  bootstrap_new PASS（2,575,378 bytes）；stage1b seed SAME:0；tests/run 140、
  v4 216/213、stage0 136+2skip 通过。

## fix: 表达式语句保留有副作用原子表达式的求值

- `stage1b/lower.mud` / `stage2/lower.mud`: 新增 `__needs_eval`，在
  ExprStmt 位置对非纯原子（含 `nbx_` 调用、嵌套 `nb_` 的装箱表达式等）
  也 emit `(void)c;` 与 `drop ir`，不再直接丢弃 `to_int(x)` / cast / 解包
  等可能 panic 的原子表达式；纯字面量构造仍不生成冗余求值；
- `tests/v4/run.py`: 新增 `panic_to_int_range`（裸表达式语句
  `typ.to_int(1.0e300);`），修复前 rc=0，修复后触发
  `to_int: float out of int range`；v4 总数 stage1b 213 / stage2 216；
- stage1b seed 重新封存 SAME:0；bootstrap_new PASS（2,557,855 bytes）；
  tests/run 140、v4 通过；README v4.56 与计划文档同步。

## fix: 可空收窄改为写入当前作用域阴影子

- `stage2/typecheck.mud`: 原先 `__set_var_type` 直接修改找到的外层作用域，
  嵌套块内 `if r is null { return }` 的收窄会在块结束后泄漏；改为将收窄
  写入当前顶层作用域（阴影绑定），新增 `__restore_var_type` 用于分支临时
  收窄的恢复，块 pop 后自动丢弃；
- `tests/v4/run.py`: stage2 专属新增 `bad_narrow_scope_leak`，验证外层 if
  块内的提前 return 收窄不会泄漏到块外；bootstrap_new PASS（2,554,660
  bytes）；v4 215/212、tests/run 140 通过；文档同步。

## test: 补 type 模块转换/type_of 运行期回归

- `tests/v4/run.py`: 新增 `type_conversions_runtime`，覆盖 type_of 对
  int/float/str/arr/rec/null 的名字与 to_int 正负截断、to_float 转换；
  两种编译器均通过；v4 总数 stage1b 212 / stage2 214；文档同步。

## docs: 记录 vec 直接下标内联实验回退

- `docs/perf-plan.md` §9: 补充 vec.get/set fast path 改用直接字段下标
  vals[0]/vals[1] 的两次基准（median 98% / 101%，噪声范围），因收益不稳定
  且需 header/golden/seed 变更而回退；运行时恢复 2,554,218 bytes fixpoint。

## test: 补比较/逻辑/in/is 运行期算子回归

- `tests/v4/run.py`: 新增 `operators_runtime`，覆盖 `< <= > !=`、字符串
  `==/!=`、`in/not in`（arr）、str? 与 null `==`、可空 record `is/is not`、
  `and/or` 运行期结果；两种编译器均通过；v4 总数 stage1b 211 / stage2 213；
  文档同步。

## test: 补 match 标量运行期回归

- `tests/v4/run.py`: 新增 `match_scalars_runtime`，覆盖 int/float/str/null
  字面量模式与 `_` 通配运行期分支；两种编译器均通过；v4 总数
  stage1b 210 / stage2 212；文档同步。

## test: 扩展 nullable_narrowing 覆盖 break 守卫

- `tests/v4/run.py`: `nullable_narrowing` 新增 `break_get`，验证 while 内
  `if r is null { break }; out = r.a`；stage2 通过，v4 总数不变
  （stage1b 209 / stage2 211）。

## test: 补 record 模块运行期回归

- `tests/v4/run.py`: 新增 `record_ops_runtime`，覆盖 rec.field/set_field/
  has_field/keys 运行期值、键顺序与 string.join 配合；两种编译器均通过；
  v4 总数 stage1b 209 / stage2 211；文档同步。

## test: 补 format 多占位符非标量实参 panic 回归

- `tests/v4/run.py`: 新增 `panic_format_non_scalar_multi`，覆盖通用多占位符
  路径的 `to_string: cannot convert value` 错误与退出码 2；两种编译器均
  通过；v4 总数 stage1b 208 / stage2 210；文档同步。

## feat: nullable narrowing 覆盖 break/continue 终止分支

- `stage2/typecheck.mud`: 无 else 的 `if r is null` 分支末尾为
  `return` / `break` / `continue` 时同样在后续语句收窄；
- `tests/v4/run.py`: `nullable_narrowing` 新增 `continue_get`（while 内
  `if r is null { continue }; return r.a`）；bootstrap_new PASS
  （2,554,218 bytes）；v4 总数不变（stage1b 207 / stage2 209）。

## test: 扩展 nullable_narrowing 覆盖 else-if 与字段赋值

- `tests/v4/run.py`: `nullable_narrowing` 增加 `pick3`（else-if 中字段访问）
  与 `bump`（收窄后字段赋值/读回）；stage2 通过，v4 总数不变
  （stage1b 207 / stage2 209）。

## test: 补 format 非标量实参 panic 回归

- `tests/v4/run.py`: 新增 `panic_format_non_scalar`，覆盖单占位符带字面段
  路径的 `to_string: cannot convert value` 错误与退出码 2；两种编译器均
  通过；v4 总数 stage1b 207 / stage2 209；文档同步。

## test: 补 format 多参数标量混合回归

- `tests/v4/run.py`: 新增 `format_multi_scalars`，覆盖通用路径的
  int/float/str/null 混合多占位符与带字面段模板；两种编译器均通过；
  v4 总数 stage1b 206 / stage2 208；文档同步。

## test: 扩展 nullable_narrowing 覆盖 is not null + return

- `tests/v4/run.py`: `nullable_narrowing` 增加 `pick2`，验证
  `if r is not null { return r.a }; -1` 的 then 分支收窄；stage2 通过，
  总数不变（stage1b 205 / stage2 207）。

## test: 防止可空收窄过度生效回归

- `tests/v4/run.py`: 新增 `bad_nullable_no_narrow`，验证无提前 return 的
  `if r is null {...} else {...}` 之后 `r.a` 仍按 nullable 报错；两种编译器
  均通过；v4 总数 stage1b 205 / stage2 207；文档同步。

## feat: stage2 可空引用流敏感收窄

- `stage2/typecheck.mud`: 新增 `__set_var_type`；`__if` 识别
  `r is null` / `r is not null` 条件（r 为可空局部变量），在 then/else
  分支收窄为具体类型或 null；无 else 且 then 末尾为 return 时，在后续语句
  永久收窄（`is null` -> 非空，`is not null` -> null）；分支结束后恢复原类型；
- 支持 `if r is null { return -1 }; r.a` 与 `if r is null {...} else { r.a }`；
- `tests/v4/run.py`: stage2 专属新增 `nullable_narrowing`；v4 206 项
  （stage1b 204 + stage2 专属 2）；注解覆盖率 536/630（85.1%）；
  bootstrap_new PASS（2,552,673 bytes）；tests/run 140、v4 通过。

## docs: README v4.54 修订记录

- `README.md`: 新增 v4.54 修订记录，汇总 typecheck 诊断还原、可空 record/
  cast/parse_int panic/array 回归、gc_stress 扩展与 vec 读取优化回退实验。

## test: 补 parse_int 非法/溢出 panic 回归与可空收窄缺口记录

- `tests/v4/run.py`: 新增 `panic_parse_int_invalid`、
  `panic_parse_int_overflow`，校验运行期错误文本与退出码；两种编译器均
  通过；v4 总数 stage1b 204 / stage2 205；
- `docs/v4-rewrite-plan.md`: 记录可空引用尚无 `is null` 流敏感类型收窄的
  当前缺口；README/changelog 同步。

## test: 补 float->int 越界/NaN cast panic 回归

- `tests/v4/run.py`: 新增 `panic_cast_float_range`（1e300<int>）与
  `panic_cast_nan`（0.0/0.0<int>），校验运行期
  `cast: float out of int range` 与退出码；两种编译器均通过；v4 总数
  stage1b 202 / stage2 203；文档同步。

## test: 补可空 record 返回/参数回归

- `tests/v4/run.py`: 新增 `nullable_record_return`，覆盖 `<record[a:int]?>`
  返回 null/record、参数传递及 `is null` 判断；两种编译器均通过；v4 总数
  stage1b 200 / stage2 201；文档同步。

## fix: 补齐 typecheck 多行诊断的类型名还原

- `stage2/typecheck.mud`: `__unify_hard`/cast/比较/赋值/类型实际参数等多行
  `string.format` 诊断参数遗漏的 kind 整数改用 `__tk_name(...)` 还原为
  类型名；bootstrap_new PASS（2,540,510 bytes）；tests/run 140、v4
  200/199 通过；README v4.53 产物字节数同步。

## test: 加强 gc_stress 覆盖 map/vec/format 新路径

- `tests/v4/run.py`: gc_stress 循环扩展为 8 轮，加入双占位符 format、
  map 删除重插、vec 跨块增长(40)/set/pop/get 与 option 包装；两种编译器
  NB_GC=stress 通过；v4 总数不变（stage1b 199 / stage2 200）。

## docs: 补充 vec 读取直绑/内联负收益记录

- `docs/perf-plan.md` §9: 记录 vec.get/set 私有 c_bind + 导出 lambda 包装
  并内联到 nbrt.h 的实验（median 慢 1–2%），已回退；运行时恢复
  2,539,833 bytes fixpoint 状态。

## docs: 更新整数化后的 profiling 结果

- `docs/perf-plan.md` §9: 更新 typecheck Node.kind 整数化后的 winsample
  热点（233 samples，nb_eq 18.8%→7.3%，nbx_rec_at 10.3% 为首）；记录
  vec.get/set 改 runtime 直绑因 c_bind 导出 glue 开销更大而回退的实验。

## refactor: stage2 typecheck 类型节点 kind 整数化

- `stage2/typecheck.mud`: Node.kind 由字符串改为整数编码
  K_VAR/K_UNKNOWN/K_INT/K_FLOAT/K_STR/K_NULL/K_HANDLE/K_REC/K_ARR/
  K_OPTION/K_FN/K_NULLABLE，新增 `__tk_name` 供诊断还原名字；`__kind` /
  `__new_node` / `__is_ref_kind` / `__kbit` / `__mask_ok` / `__is_arr_kind`
  及全部比较/规则/模式匹配分支同步改整数；auto_types 输出仍保持字符串名；
- bootstrap_new PASS fixpoint 2,539,833 bytes（较 2,553,469 缩小 13,636）；
  tests/run 140、v4 200（stage2）/199（stage1b）通过；注解覆盖率 535/629
  （85.1%）；相对前版基准约 100–101%。

## test: 补 Option/vec 运行期 panic 回归

- `tests/v4/run.py`: 新增 `panic_option_unwrap`、`panic_option_expect`、
  `panic_vec_get_empty`，校验 Option/vec 运行期错误文本与退出码；两种编译器
  均通过；v4 总数 stage1b 199 / stage2 200；文档同步。

## test: 补 format int64 边界回归

- `tests/v4/run.py`: 新增 `format_int_limits`，覆盖 `{}`、单占位符带前后
  字面段与双占位符场景下 INT64_MIN/INT64_MAX 的十进制输出；两种编译器均
  通过；v4 总数 stage1b 196 / stage2 197；文档同步。

## perf: format 单占位符 float 只格式化一次

- `runtime/nbrt_value.c`: `nb_format_values` 单占位符带字面段快路径中
  float 复用已计算长度的 `ftmp` 直接 `memcpy`，不再第二次 `snprintf`；
  bootstrap_new PASS（2553469 bytes）；tests/run 140、v4 196/195 通过；
  相对前版 min/median 100%（mean 略降）。

## test: 补 array 全 API 回归

- `tests/v4/run.py`: 新增 `array_ops_extra`，覆盖 get_or/first_opt/
  last_opt/is_empty/reverse/swap/index_of/last_index_of/contains/count/
  min/max/sum/product/find_opt/find_last_opt/copy/fill/concat/reversed/
  unique/first/last；两种编译器均通过；v4 总数 stage1b 195 / stage2 196；
  文档同步。

## test: stage2 strict-std clean 模块回归与文档校正

- `tests/v4/run.py`: stage2 专属新增 `strict_std_stage2_clean`，验证导入
  `gc/array/record/type` 的模块在 `--strict-std` 下 rc=0；v4 总数
  stage1b 194 / stage2 195；
- `docs/v4-rewrite-plan.md` / `README.md`: 澄清 `string/io/fs` 自身错误清零，
  但传递导入会检查 option/vec，因此当前可达 clean 模块仅 gc/array/record/type。

## test: 补 vec 全 API 回归

- `tests/v4/run.py`: 新增 `vec_ops_extra`，覆盖 reserve/set/get_opt/get_or/
  first_opt/last_opt/to_array/insert_at/remove_at/contains/index_of/count/
  swap/reverse/sum/product/min/max/last_index_of/sorted/find_opt/
  find_last_opt/unique/slice/clone/concat/clear/is_empty/resize/extend；
  两种编译器均通过；v4 回归总数 193→194；文档同步。

## docs: 记录最新 profiling 热点与回退实验

- `docs/perf-plan.md` §9: 补充 277-sample winsample 热点分布，并记录
  `nb_eq` 慢路径拆分、`nbx_field_c_lookup` 强制内联等负收益回退实验。

## test: 补 map 删除后重插回归

- `tests/v4/run.py`: 新增 `map_churn_reinsert`，120 键插入、删除全部偶数键、
  校验奇数键与已删键、重插偶数键并检查长度/值；两种编译器均通过；v4
  回归总数 192→193；文档同步。

## test: 补 format 花括号转义混合回归

- `tests/v4/run.py`: 新增 `format_braces_mix`，覆盖 `{{`/`}}` 与占位符
  混合、前缀/后缀字面段及多参数场景；两种编译器均通过；v4 回归总数
  191→192；文档同步。

## perf: nbx_arr_alloc 强制内联

- `runtime/nbrt_data.c`: `nbx_arr_alloc` 标记 `NBX_LEAF`，在数组创建/vec 块
  分配同 TU 内强制内联；bootstrap_new PASS（2553469 bytes）；tests/run 140、
  v4 191 通过；相对前一版 median 约 98%（min 101%，噪声范围内）。

## docs: README v4.52 修订记录

- `README.md`: 新增 v4.52 修订记录，汇总 `vec.push` 扩容/新块、`-O3 -flto`、
  map/string/Option 回归与当前测试/覆盖率状态。

## perf: stage2 自举构建改用 -O3 -flto

- `tests/bootstrap_new.py`: `build_c` 编译 flags 由 `-O2 -flto` 改为
  `-O3 -flto`；bootstrap_new PASS（2553469 bytes）；tests/run 140、v4 191
  通过；相对前一版 median 97%（min 99%）；

## test: 补字符串相等边界回归

- `tests/v4/run.py`: 新增 `string_eq_edges`，覆盖空串、短串、16 字节边界、
  >16 字节 memcmp 路径、动态 slice 长串与可空字符串 null 比较；两种编译器
  均通过；v4 回归总数 190→191；文档同步。

## test: 补 Option 组合子静态类型回归

- `tests/v4/run.py`: 新增 `option_static_combinators`，在 `<Option<T>>`
  注解上下文中校验 map/filter/and_then/or_else/or_with/flatten/zip/xor/
  to_array/unwrap_or_else/map_or/map_or_else 的元素类型推断与返回类型；
  两种编译器均通过；v4 回归总数 189→190；文档同步。

## test: 补 Option 组合子完整回归

- `tests/v4/run.py`: 新增 `option_combinators`，覆盖 map/filter/and_then/
  or_else/or_with/flatten/zip/xor/unwrap_or_else/map_or/map_or_else/
  contains/expect/to_array 的 some/none 分支；两种编译器均通过；v4 回归
  总数 188→189；文档同步。

## test: 补 map clone/extend/values 回归

- `tests/v4/run.py`: 新增 `map_clone_extend_values`，覆盖 clone 独立性、
  extend 合入、values 插入序及与 array.len/at 配合；两种编译器均通过；
  v4 回归总数 187→188；文档同步。

## perf: vec.push 新块直接分配填充

- `runtime/nbrt_data.c`: `nbx_vec_push_slow` 新建块改为直接
  `nbx_arr_alloc(32)` + `nbx_fill_vals(..., nb_null())`，避免 `nb_filled`
  的参数检查/包装；bootstrap_new PASS（2553469 bytes）；tests/run 140 +
  v4 187（两种编译器）通过；相对前一版约 100–101%。

## perf: vec.push 扩容路径直接重建块数组

- `runtime/nbrt_data.c`: `nbx_vec_push_slow` 跨块扩容不再经 `nb_arr_grow`，
  直接分配新 blocks 数组并复制块指针、填入新块；保留结构初始化顺序
  （先置 `items=NULL`）以通过 GC stress；
- bootstrap_new PASS（2553469 bytes）；tests/run 140 + v4 187（两种编译器）
  通过；相对前一版 median 约 98%；无 golden/seed 变化。

## docs: 更新 perf-plan §9 当前热路径状态

- `docs/perf-plan.md`: 记录 runtime `nb_format_values`/`nb_vec_push` 内联、
  stage2 string/vec/map/io 直绑与局部化、strict-std 通过模块与当前
  guardrail 约 22% 状态。

## test: 补 map.remove_opt 插入序回归

- `tests/v4/run.py`: 新增 `map_remove_opt_order`，覆盖 remove_opt 命中/未命中
  及删除中间键后其余键顺序/查找保持；两种编译器均通过；v4 回归总数
  186→187；

## refactor: map.remove/remove_opt 局部化字段

- `stage2/std/core/map.mud`: `remove` / `remove_opt` 左移循环将
  `keys/vals/size` 提到局部变量，减少循环内字段访问；
- bootstrap_new PASS（2553469 bytes）；tests/run 140 + v4 186 通过；相对
  前一版约 101–102%（Windows 噪声范围内）；无 golden/seed 变化。

## perf: stage2 vec.push 直绑 runtime

- `stage2/std/core/vec.mud`: 删除 `push` 包装 lambda，直接导出
  `c_bind_func("nb_vec_push", ...)`；配合 header 内联快路径，相对前一版
  min/median 约 96–99%；
- fixpoint 2546361→2552982 bytes（内联快路径在调用点展开）；覆盖率
  534/628（85.0%）；
- bootstrap_new PASS；tests/run 140 + v4 186（两种编译器）通过；无
  golden/seed 变化。

## perf: map.put 局部化 keys/vals/size

- `stage2/std/core/map.mud`: `put` 在未命中插入路径将 `size/keys/vals`
  提到局部变量，仅在扩容时重读 keys/vals，减少热路径字段访问；
  fixpoint 2546091→2546361 bytes；
- bootstrap_new PASS；tests/run 140 + v4 186（两种编译器）通过；相对前一版
  median 约 98%。

## docs: README 增补 v4.51 修订记录

- 汇总 runtime format/vec_push/map 热路径、strict-std 通过模块、注解覆盖率
  与 v4 回归 186 项状态。

## refactor: map.__insert_pos 局部化字段

- `stage2/std/core/map.mud`: `__insert_pos` 将 `keys/slots` 提到局部变量，
  减少循环内字段访问；fixpoint 2545961→2546091 bytes；
- bootstrap_new PASS；tests/run 140 + v4 186 通过；相对前一版约 100%。

## perf: map 移除 __hashed 包装

- `stage2/std/core/map.mud`: 删除 `__hashed` 包装 lambda，`__insert_pos` /
  `__find` 直接调用 `__is_str`；fixpoint 2546541→2545961 bytes；
- 覆盖率 534/629（84.9%）；tests/run 140 + v4 186 通过；相对前一版约 99%。

## refactor: 移除 stage2 map 未使用的 type import

- `stage2/std/core/map.mud`: 删除未使用的 `std/core/type` import（键类型判断已
  用本地 `__is_str` 绑定）；依赖注释同步；fixpoint 2546701→2546541 bytes；
- bootstrap_new PASS；tests/run 140 + v4 186 通过；相对前一版约 99–100%。

## test: 补 vec 跨多块扩容回归

- `tests/v4/run.py`: 新增 `vec_grow_many`，push 1000 个 int 后验证
  len/首尾 get/pop（覆盖 `nb_vec_push` 内联 fast path、跨块扩容 slow path
  与 vec.get）；两种编译器均通过；v4 回归总数 185→186；
- 文档同步 v4 回归数。

## perf: nb_vec_push 快路径内联

- `runtime/nbrt.h` / `nbrt_data.c`: `nb_vec_push` 快路径（tag/shape 缓存命中、
  块内直接写入并递增 size）内联到公共头；形状缓存改为跨 TU 的
  `nbx_vsh/nbx_vib/nbx_vis`，慢路径/扩容/错误处理走外部
  `nbx_vec_push_slow`，错误文本不变；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）并刷新 golden modules/shapes；
- bootstrap_new PASS（2546701 bytes）；tests/run 140 + stage0 136+2skip + v4
  185（两种编译器）通过；相对前一版 median 约 96%。

## test: 补单占位符带字面段 format 回归

- `tests/v4/run.py`: 新增 `format_single_literals`，覆盖 `a{}b` 模板配合
  int/float/str/null 的格式化（stage1b nblang 路径与 stage2 runtime 快路径
  均通过）；v4 回归总数 184→185；
- 文档同步 v4 回归数。

## perf: nb_format_values 单占位符快路径

- `runtime/nbrt_value.c`: 参数数=1 且模板仅含一个 `{}`（前后可带字面段）时
  直接定位并一次分配拼接（支持 str/int/float/null），避免通用两遍扫描；
- tests/run 140 + v4 184（stage2）通过；相对前一版 median 约 97%；
  无 golden/seed 变化（固定 C 输出不变）。

## test: 补大表 map 哈希/删除回归

- `tests/v4/run.py`: 新增 `map_hash_large`，插入 100 个字符串键后验证
  len/get/has/remove 以及 key 删除后的状态（stage1b 小表/哈希路径与
  stage2 runtime 路径均通过）；v4 回归总数 183→184；
- 文档同步 v4 回归数。

## perf: stage2 string.slice 直绑 runtime

- `stage2/std/core/string.mud`: 删除 `slice` nblang 包装 lambda，改为直接
  `c_bind_func("nb_slice", ...)`；fixpoint 2548360→2545638 bytes；
- 覆盖率 534/630（84.8%）；tests/run 140 + v4 183 通过；相对前一版约 99%。

## perf: stage2 map 哈希与查找循环局部化

- `stage2/std/core/map.mud`: `__hash_str` 预先取 `array.len(s)`，避免每字节
  重算长度；`__find_linear` / `__find` 将 `keys/slots/size` 提到局部变量，
  减少循环内字段读取；
- bootstrap_new PASS（2548360 bytes）；tests/run 140 + v4 183（两种编译器）
  通过；相对前一版约 100–101%（噪声范围内）；无 golden/seed 变化。

## v4: 内联 parser 赋值目标 recv 访问

- `stage2/parser.mud`: 删除未标注 helper `__assign_target_recv`，在
  `__check_assign_target` 中改用私有 `nb_field` 动态绑定读取 `recv`，避免
  严格 record 形状阻塞；parser 未注解 12→11 项；
- 覆盖率 535/631（84.8%）；fixpoint 2548107→2547992 bytes；
- bootstrap_new PASS；tests/run 140 + v4 183（两种编译器）通过；文档同步。

## v4: 注解 parser.__parse_binding

- `stage2/parser.mud`: `__parse_binding` 参数（完整 Parser state / mode /
  top_level）与返回 Let/Var 统一形状 record 补齐注解；其余异构表达式/语句
  解析链仍待统一 AST 节点表示；
- 覆盖率 535/632（84.7%），parser 未注解 13→12 项；
- bootstrap_new PASS（2548107 bytes）；tests/run 140 + v4 183（两种编译器）
  通过；文档同步。

## test: 补 int 转字符串边界回归

- `tests/v4/run.py`: 新增 `to_string_limits`，覆盖 INT64_MIN/INT64_MAX 的
  十进制输出（stage1b nblang 转换与 stage2 runtime `nb_value_to_string`
  均通过）；v4 回归总数 182→183；
- 文档同步 v4 回归数。

## perf: nb_format_values 零拷贝快路径

- `runtime/nbrt_value.c`: `nb_format_values` 增加空模板/无花括号空参直接返回
  模板，以及唯一占位符 `"{}"` 返回 `nb_value_to_string(参数)`（str 参数零拷贝）
  的快路径；错误行为与通用路径一致；
- tests/run 140 + stage0 136+2skip + v4 182（两种编译器）通过；相对前一版
  min/median 约 100–101%（Windows 噪声范围内）；无 golden/seed 变化。

## test: 补 string.format 错误语义回归

- `tests/v4/run.py`: 新增 `format_err_short` / `format_err_extra` /
  `format_err_brace`，分别锁定 `format: not enough arguments` /
  `format: too many arguments` / `format: unbalanced braces` 的 panic 行为
  （两种编译器均通过）；v4 回归总数 179→182；
- 文档同步 v4 回归数 182 与 v4.50 修订记录。

## v4/perf: runtime 实现 string.format（nb_format_values）

- `runtime/nbrt.h` / `nbrt_value.c`: 新增 `nb_format_values(tpl, args)`，
  两遍扫描模板：第一遍校验参数标量类型/占位符计数/花括号并计算总长度，
  第二遍一次分配并写入 str/int/float/null（int 用缓冲内十进制，float 用
  `%.17g`）；错误文本保持 `format: not enough arguments` /
  `format: too many arguments` / `format: unbalanced braces` /
  `to_string: cannot convert value`；
- `stage2/typecheck.mud`: 特殊签名表登记 `nb_format_values`
  （`fn(str, unknown) -> str`）；
- `stage2/std/core/string.mud`: `format` 改为 `c_bind_func` 直绑，删除原
  nblang format 扫描、`__fmt_parts/__fmt_strs` 缓冲、`__fmt_fast/__fmt_ok`
  绑定与未用的 `__int_to_string/to_string_float` 绑定；
- `--strict-std` 下 `string` 未解析类型清零并通过（剩余仅 vec/option 泛型）；
- 注解统计 534/632（84.5%）；重新封存 `stage1b/seed/nblc.c`（SAME:0）并
  刷新 golden modules/shapes；bootstrap_new PASS（2548081 bytes）；
- tests/run 140 + stage0 136+2skip + v4 179（两种编译器）通过；相对前一版
  min/median 约 96–97%。

## perf: stage2 string.to_string 直绑 runtime

- `stage2/std/core/string.mud`: 删除 `to_string` nblang 包装 lambda，直接以
  `c_bind_func("nb_value_to_string", ...)` 导出；删除不再使用的
  `std/core/type` import；
- 注解统计 535/633（84.5%）；fixpoint 2542027→2541319 bytes；
- tests/run 140 + v4 179（两种编译器）通过；相对前一版 min/median 约 98%。

## perf: runtime 标量统一 to_string

- `runtime/nbrt.h` / `nbrt_value.c`: 新增 `nb_value_to_string`，按标签直接
  分派 int（`nb_int_to_string`）/float（`nb_to_string_float`）/str/null；
- `stage2/typecheck.mud`: 特殊签名表登记 `nb_value_to_string`
  （`fn(unknown) -> str`）；
- `stage2/std/core/string.mud`: `to_string` 直接调用绑定，删除 4 次类型谓词
  调用；fixpoint 2535380→2542027 bytes 中净减约 0.4 KB；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）并刷新 golden modules/shapes；
- tests/run 140 + stage0 136+2skip + v4 179（两种编译器）通过；相对前一版
  min/median 约 99%。

## v4: parser 关键字首字节分派

- `stage2/parser.mud`: 新增 `__kw_id`（按首字节分组比较）统一识别关键字；
  `__is_keyword`、`__parse_primary`、`__parse_statement` 改用整数关键字 id，
  替代逐条字符串比较；保留 `-ast`/诊断文本不变；
- 注解覆盖率 536/634（84.5%，新增 `__kw_id`）；
- bootstrap_new PASS（2542458 bytes）；tests/run 140 + v4 179（stage2）
  通过；bench 相对前一版约 99–101%（Windows 噪声范围内）。

## v4: io.say/print 参数使用有限类型集合

- `stage2/std/core/io.mud`: `say` / `print` 的参数标注为
  `<int,float,str,null>`（与 `string.to_string` 的类型集合一致）；
- `--strict-std` 下 `io` 未解析类型清零（通过），总错误数 9→8；剩余仅
  `vec` / `option` 泛型与 `string.format` 动态数组参数；
- bootstrap_new PASS（2535380 bytes）；tests/run 140 + stage0 136+2skip + v4
  179（两种编译器）通过；文档同步 strict-std 状态。

## v4: 多返回类型集合返回多态类型变量

- `stage1b/typecheck.mud` / `stage2/typecheck.mud`: `__make_sig` 对多返回
  类型集合（如 `<int,null>`）使用 `__poly_var`，避免严格模块因返回槽
  未绑定而报未解析类型；
- `--strict-std` 下 `io` 未解析数 3→2，`string` 保持 1；带 `<int,null>`
  返回类型的用户函数在 `--strict` 下通过；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）；`strict_ok` 增加 `<int,null>`
  返回函数用例；
- bootstrap_new PASS（2535380 bytes）；tests/run 140 + stage0 136+2skip + v4
  179（两种编译器）通过。

## v4: 有限类型集合参数标记为多态

- `stage1b/typecheck.mud` / `stage2/typecheck.mud`: lambda 参数的多类型
  集合（如 `<int,str>`）改用 `__poly_var` 建立类型变量，不再在 strict
  模块检查中留下未解析类型；
- `--strict-std` 下 `string` 未解析数 2→1（剩余 1 来自 vec/动态边界），
  `io` 保持 3；`to_string` 等有限类型集合标注在 `--strict` 下可直接通过；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）；
- `tests/v4/run.py` 的 `strict_ok` 增加 `<int,str>` 参数函数用例；
- bootstrap_new PASS（2534667 bytes）；tests/run 140 + stage0 136+2skip + v4
  179（两种编译器）通过。

## v4: 同步 stage1b option.none 多态修复并补 strict 回归

- `stage1b/typecheck.mud`: `option.none()` 与 stage2 同步改为返回
  `__poly_var`，避免 `--strict` 在 `Option<T>` 分支返回场景报未解析类型；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）；
- `tests/v4/run.py` 的 `strict_ok` 用例加入 `if ... { option.none() } else
  { option.some(1) }` 的 `Option<int>` 返回场景，锁住该回归；
- bootstrap_new PASS（2534667 bytes）；tests/run 140 + stage0 136+2skip + v4
  179（两种编译器）通过。

## v4: option.none 返回多态类型变量

- `stage2/typecheck.mud`: `__option_call` 的 `none()` 分支用 `__poly_var`
  代替普通 `__var`，使 `Option<T>` 空值不再在严格模块检查中留下未解析类型；
- `--strict-std` 下 `fs` 已无不解析类型（通过），`string` 未解析数 4→2，
  `io` 5→3（剩余来自 vec 泛型调用 / c_bind value 角色）；
- fixpoint PASS（2534667 bytes）；tests/run 140 + stage0 136+2skip + v4 179
  （两种编译器）通过；文档同步 fs strict-std 状态。

## perf: nb_eq 字符串同标签快路径前置

- `runtime/nbrt.h`: `nb_eq` 先判断 `str && str` 并直接走字符串比较，
  减少字符串相等比较时的标签分支层数；整数快路径仍保留在其后；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）并刷新 golden modules/shapes；
- fixpoint PASS（2534667 bytes）；tests/run 140 + stage0 136+2skip + v4 179
  （两种编译器）通过；相对前一版 min/median 约 99–100%。

## perf: 标量运算/转换辅助强制内联

- `runtime/nbrt.h`: `nb_float` / `nb_null` / `nb_add` / `nb_sub` /
  `nb_mul` / `nb_negate` 与 `nbx_cmp_ib` / `nbx_len_i` /
  `nbx_to_int_i` / `nbx_unbox_i` / `nbx_unbox_f` / `nbx_cast_fi` /
  `nbx_cast_if` / `nbx_to_float_d` / `nbx_rec_val` 改为 `NBX_LEAF`；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）并刷新 golden modules/shapes；
- fixpoint PASS（2534692 bytes）；tests/run 140 + stage0 136+2skip + v4 179
  （两种编译器）通过；相对前一版 min/median 约 100–101%。

## perf: 字段/下标读写原语强制内联

- `runtime/nbrt.h`: `nbx_rec_at` / `nb_at` / `nbx_at_i` /
  `nbx_rec_put_u` / `nbx_arr_put_u` / `nbx_set_at_i` / `nb_set_at`
  由普通 `static inline` 改为 `NBX_LEAF` 强制内联；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）并刷新 golden modules/shapes；
- fixpoint PASS（2534932 bytes）；tests/run 140 + stage0 136+2skip + v4 179
  （两种编译器）通过；相对前一版 min/median 约 99%，对 stage0 约 23–24%。

## perf: vec_push 与 nbx_arr 分支预测标注

- `runtime/nbrt_data.c`: `nbx_arr` 标签检查与 `nb_vec_push` 形状缓存/
  扩容分支标注 `NBX_UNLIKELY`，把冷路径移出主执行流；
- tests/run 140 + v4 179（两种编译器）通过；相对前一版 median 约 100%
  （Windows 噪声范围内）；无 golden/seed 变化。

## perf: runtime int 转十进制

- `runtime/nbrt.h` / `nbrt_value.c`: 新增 `nb_int_to_string`（手工十进制，
  处理 INT64_MIN）；
- `stage2/typecheck.mud`: 特殊签名表登记 `nb_int_to_string`；
- `stage2/std/core/string.mud`: `__int_to_string` 改为 `c_bind_func`
  绑定，删除 nblang 数字缓冲与转换循环；注解统计 535/633；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0）并刷新 golden modules/shapes；
- fixpoint PASS（2535044 bytes）；tests/run 140 + stage0 136+2skip + v4 179
  （两种编译器）通过；相对前一版 min/median 约 99–100%。

## refactor: stage2 string.to_string 使用类型谓词

- `stage2/std/core/string.mud`: `to_string` 不再调用 `type.type_of` 并
  比较字符串，改用 `type.is_int/is_float/is_str/is_null` 谓词分派；
- fixpoint PASS（2537015 bytes）；tests/run 140 + v4 179（两种编译器）
  通过；bench 相对前一版 min/median 约 100%。

## perf: field_c 去掉冗余 shape 空检查

- `runtime/nbrt.h`: `nb_field_c` 与 `nbx_field_index` 去掉 `shape == NULL`
  冗余检查（记录构造器始终设置 shape 的不变量，与 `nbx_rec_at` 一致）；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0），刷新 `tests/golden/modules.c` /
  `tests/golden/shapes.c`；
- stage2 编译器相对前一版 median 约 99%；tests/run 140 + stage0 136+2skip +
  v4 179（两种编译器）通过；bench 对 stage0 min/median 24%，guardrail PASS。

## perf: runtime 实参检查内联

- `runtime/nbrt_internal.h` / `nbrt_value.c`: `nbx_int_arg` /
  `nbx_float_arg` / `nbx_str_arg` 改为内部头内联，删除外部定义；
  错误消息保持 `<who>: want int/float/str, got ...`；
- 相对前一版 stage2 编译器 median 约 99%；
- tests/run 140 + v4 179 通过；bench 对 stage0 min/median 23%，
  guardrail PASS；文档同步 perf-plan。

## v4: stage2 AST 节点 kind 改为整数枚举

- 新增 `stage2/ast.mud`: 39 个 AST 节点 kind 整数常量与 `kind_name` 映射；
- `stage2/parser.mud` / `lower.mud` / `typecheck.mud` / `modules.mud` /
  `emit_c.mud` / `nblc.mud`: AST 记录字段 `k` 与相关类型注解改为 `int`，
  JSON/`-ast` 格式化与诊断通过 `ast.kind_name` 还原名字（输出不变）；
- 注解总数 +1（ast.kind_name 已注解），覆盖率 **536/634 (84.5%)**；
- fixpoint PASS（2537308 bytes）；tests/run 140 + v4 179（两种编译器）
  通过；bench 对 stage0 min/median 24–25%，guardrail PASS。

## perf: nb_call 错误冷路径与 bootstrap_new LTO

- `runtime/nbrt.h`: `nb_call` 的非函数错误分支提取到 cold noinline
  `nbx_call_bad`（保持 `not a function` 文本），缩小动态调用热路径；
- `tests/bootstrap_new.py`: stage2 构建默认加 `-flto`，跨编译单元内联
  runtime 调用，目标二进制约快 4%；
- 重新封存 seed（SAME:0）并刷新 golden；tests/run 140 + v4 179（两种
  编译器）通过；bench 对 stage0 guardrail PASS。

## perf: 简化 nbx_fill_vals 标量填充循环

- `runtime/nbrt_data.c`: `nbx_fill_vals` 简化为单层循环，由 C 编译器
  自行向量化/展开，去掉小块分支与 memcpy 倍增逻辑；
- 相对前一版 stage2 编译器 min/median 约 99%；
- tests/run 140 + v4 179 通过；bench 对 stage0 guardrail PASS。

## docs: README v4.48 修订记录

- README 增加 v4.48：记录 runtime 热路径二轮优化、Token.kind 整数化、
  stage2 std/lexer 移位化，以及 v4 179 / tests/run 140 / seed SAME:0
  与自编译 24–25% 状态。

## perf: nb_has_field 内联与字段名指针快路径

- `runtime/nbrt.h` / `nbrt_data.c`: `nb_has_field` 改为头文件内联，删除
  `nbrt_data.c` 外部定义；错误文本保持 `has_field: ...`；
- `nbx_field_index` 在比较字段名时先检查静态名字指针是否相同，命中免
  `memcmp`；
- 相对前一版 stage2 编译器 median 约 99%；重新封存 seed（SAME:0）并刷新
  golden；tests/run 140 + v4 179 通过；bench 对 stage0 guardrail PASS。

## perf: 算术运算 int 快路径前置

- `runtime/nbrt.h`: `nb_add` / `nb_sub` / `nb_mul` / `nb_div` / `nb_mod`
  将 `int op int` 的 tag 检查快路径移到数值校验之前，避免每次整数算术
  重复检查两次类型；错误文本保持 `add/sub/mul/div/mod`；
- 重新封存 seed（SAME:0）并刷新 golden；tests/run 140 + v4 179（两种
  编译器）通过；bench 对 stage0 guardrail PASS。

## docs: 更新 stage2 注解覆盖率

- `tools/check_static.py` 最新统计：**535/633 (84.5%)**（lexer 新增
  `__kind_name` 已注解）；`docs/v4-rewrite-plan.md` 同步计数。

## perf: 按位与移位原语内联进 runtime 头

- `runtime/nbrt.h` / `nbrt_value.c`: 将 `nb_and` / `nb_or` / `nb_xor` /
  `nb_not_bits` / `nb_shl` / `nb_shr` / `nb_not` 内联到头文件，删除
  `nbrt_value.c` 中的外部定义；错误诊断文本保持不变；
- 相对前一版 stage2 编译器 min/median 约 95%/98%；
- 重新封存 seed（SAME:0）并刷新 golden；tests/run 140 + v4 179（两种
  编译器）通过；bench 对 stage0 min/median 24%，guardrail PASS。

## perf: stage2 Token.kind 改为整数枚举

- `stage2/lexer.mud`: `TK_INT/TK_FLOAT/TK_STR/TK_IDENT/TK_OP/TK_PUNCT/TK_EOF`
  改为整数常量（0..6），`token.kind` 字段与相关函数签名改为 int；
  `format_token` 通过 `__kind_name` 映射保持 `-tokens` 输出的名字不变；
- `stage2/parser.mud` / `stage2/modules.mud` / `stage2/nblc.mud` /
  `stage2/emit_c.mud`: Token 记录类型与 kind 比较同步改为整数；
- `runtime/nbrt.h`: `nb_eq` 字符串先比较对象指针，再比较长度/字节指针；
- 重新封存 seed（SAME:0）并刷新 golden；tests/run 140 + v4 179（两种
  编译器）通过；bench 对 stage0 guardrail PASS。

## perf: stage2 std/lexer/lower 常数除法改为移位与掩码

- `stage2/std/core/vec.mud`: 分块下标 `i / 32`、`i % 32` 分别改为
  `i >> 5`、`i & 31`（所有调用点已保证非负），`reserve` 上取整同步用移位；
- `stage2/lexer.mud`: 十六进制/UTF-8 字节拆分用 `>> 4` / `>> 6` 与掩码；
- `stage2/lower.mud` / `stage2/emit_c.mud`: 八进制转义三位拆分改为移位与
  掩码；
- fixpoint PASS（2529688 bytes）；tests/run 140 + v4 179（两种编译器）通过；
  bench 对 stage0 guardrail PASS。

## docs: 校正 strict-std 当前状态

- `docs/v4-rewrite-plan.md`: 说明 `string/io/fs` 已全量注解，但
  `--strict-std` 仍会因 c_bind value 角色及对 `vec/option` 泛型函数的调用
  报少量未解析类型；泛型容器仍需类型参数支持。

## perf: 字段指针命中提前与 arg_str NUL 扫描

- `runtime/nbrt.h`: `nb_field_c` 缓存命中时先比较 shape 字段名指针，
  命中直接返回，未命中再比较长度与内容的冷分支；
- `runtime/nbrt_ffi.c`: `nbx_arg_str_slow` 用 `memchr` 做嵌入 NUL 检查，
  去掉逐字节循环与未使用变量；
- 重新封存 seed（SAME:0）并刷新 golden；tests/run 140 + v4 179 通过；
  bench 对 stage0 min/median 22%，guardrail PASS。

## perf: nb_vec_push 内联 size 类型检查

- `runtime/nbrt_data.c`: `nb_vec_push` 快路径直接检查 size 字段 tag 并读
  `u.i`，消除每次 push 对 `nbx_int_arg` 的跨编译单元调用；错误文本保持
  `vec push: want int, got ...`；
- 相对前一版 stage2 编译器 min/median 约 97%/98%；
- tests 140 + v4 179 通过；bench 对 stage0 约 22–23%，guardrail PASS。

## tools: profiler 过滤非函数节采样

- `tools/prof.py` winsample 聚合时跳过 addr2line 解析为节名（如 `.rsrc`）
  的采样点，避免数据/资源节样本污染函数占比分母；
- stage2 剖析可正常输出纯函数占比；无编译器产物改动。

## perf: arena bump 快路径内联到 runtime 内部头

- `runtime/nbrt_internal.h` / `nbrt_core.c`: 将 `nbx_arena_bump` 的对齐与
  当前块 bump 快路径内联到内部头，仅在新块分配时调用外部
  `nbx_arena_bump_slow`；`nbx_blocks` 改为 runtime 内部全局；
- 相对前一版 stage2 编译器 min/median 约 98%；
- tests 140 + 177 通过，golden 不变；文档同步 perf-plan。

## tests: io.read_byte 文件读取回归

- `tests/v4/run.py`: 新增 `read_byte_file`，用临时文件验证
  `io.read_byte` 依次返回字节码位 65/90，EOF 返回 null；
- v4 回归增至 179 项，stage1b 与 stage2 两种编译器（各自 std）均通过；
- 文档同步当前回归计数。

## tests: to_string 标量四种类型回归

- `tests/v4/run.py`: 新增 `to_string_scalars`，覆盖 int/float/str/null
  四种标量的 string.to_string 输出；v4 回归增至 178 项；
- stage1b 与 stage2 两种编译器（各自 std）均通过全部 178 项；
- 文档同步当前 v4 回归计数。

## tests: v4 strict 用例按编译器选择 std 根

- `tests/v4/run.py`: 提取 `stage_root_for`，编译错误、`--strict`、
  `--strict-std` 等手工 nblc 调用统一按编译器路径选择 `stage2` / `stage1b`
  的 std 根；
- stage1b 与 stage2 两种编译器均通过全部 177 项 v4 回归（stage2 路径下
  strict-std 用例也检查 stage2 std）。

## docs: README v4.47 修订记录

- README 增加 v4.47 记录：stage2 注解覆盖率 534/632 (84.5%)、string/io/fs
  全量注解、tests/v4 链接 stage2/std、runtime 热路径优化与自编译约 22–23%。

## perf: nb_eq 恢复 int 快路径并补充三占位符 format 回归

- `runtime/nbrt.h`: `nb_eq` 在 tag 分派前增加 `int == int` 快路径，
  避免 int 比较先落入字符串分支；相对前一版编译器 median 约 97%；
- `tests/v4/run.py`: `format_edges` 增加三占位符
  `string.format("{} {} {}", [1, 2, 3])` 用例；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过
  （stage1b/stage2）；bench 对 stage0 min/median 23%/22%，guardrail PASS。

## perf: nb_eq 优先判定字符串 tag

- `runtime/nbrt.h`: `nb_eq` 同 tag 分派中把字符串分支提到 int 之前
  （编译器大量 kind/text 字符串比较）；
- 相对前一版 stage2 编译器约 99%；重新封存 seed（SAME:0）并刷新 golden；
- tests 140 + 177 通过；bench 对 stage0 min/median 23%，guardrail PASS。

## tools: 收紧 check_static allowlist

- `tools/check_static.py`: 移除 `std/core/string.mud` 与 `std/core/io.mud`
  的豁免；两者已全量注解，后续出现未标注函数会直接失败；
- 当前允许未标注仅剩 `parser.mud`、`emit_c.mud` 动态边界与
  `vec/map/option` 泛型容器。

## stage2 静态化：io.read_byte 有限返回类型

- `stage2/std/core/io.mud`: `read_byte` 标注 `(fd<int>)<int,null>`，
  保持 EOF 返回 null / 否则字节码位的语义；
- `std/core/io.mud` 8/8 全部注解；总覆盖率 **534/632 (84.5%)**；
- fixpoint PASS（2529925 bytes），tests/run 140 + tests/v4 177 通过
  （stage1b/stage2 两种编译器）；bench 对 stage0 min/median 22–23%，
  guardrail PASS。

## stage2 静态化：string.to_string 有限类型集合

- `stage2/std/core/string.mud`: `to_string` 参数标注有限类型集合
  `<int,float,str,null>`、返回 `str`，分支内使用显式转换；不支持类型仍
  走 `panic("to_string: cannot convert value")`；
- `std/core/string.mud` 55/55 全部注解，总覆盖率 **533/632 (84.3%)**；
- fixpoint PASS（2529898 bytes），tests/run 140 + tests/v4 177 通过；
  bench 对 stage0 min/median 22%，guardrail PASS。

## tests: stage2 编译器使用自带 std 运行 v4 回归

- `build.py`: `stage_root_for` 识别 `stage2` 路径并选择 `stage2/std`，
  使 `tests/v4/run.py stage2/bin/nblc1.exe` 的 run 用例真正链接 stage2 std；
- `tests/v4/run.py`: 编译错误用例同样按编译器路径选择 `stage2` / `stage1b`
  的 std 根；stage1b 与 stage2 两种编译器均通过全部 177 项 v4 回归。

## perf: 内联 nb_arity 参数个数检查

- `runtime/nbrt.h` / `nbrt_data.c`: 将 `nb_arity` 改为头文件内联函数，
  消除每个函数入口的跨编译单元调用；错误路径仍走外部
  `nb_panic_arity`；
- 相对前一版 stage2 编译器 min/median 约 97%/98%；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过；
  bench 对 stage0 min/median 22%，guardrail PASS。

## perf: 字段缓存快路径校验后移与 v4 性能记录

- `runtime/nbrt.h`: `nb_field_c` 热路径仅保留 shape 非空与缓存命中校验，
  键长/空键校验移入 cold `nbx_field_c_lookup`；缓存命中补 `key != NULL`
  保护；
- `docs/perf-plan.md` 新增第 9 节记录 v4 stage2 运行期热路径与优化项；
- 相对前一版 stage2 编译器 median 约 98%；bench 对 stage0 min/median
  23%，guardrail PASS；重新封存 seed（SAME:0）并刷新 golden。

## perf: 静态字段下标快路径去掉 shape 越界检查

- `runtime/nbrt.h`: `nbx_rec_at` 仅保留记录 tag 检查，字段下标由编译器
  静态确定时直接读取 `vals[k]`；字段越界由静态形状推断/模块 export
  下标保证（动态字段访问仍走 `nb_field_c`）；
- 相对前一版 stage2 编译器 min/median 约 98%/94%；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过；
  bench 对 stage0 min/median 23%，guardrail PASS。

## perf: 字段读取快路径去掉冗余 shape 空指针检查

- `runtime/nbrt.h`: `nbx_rec_at` 依赖所有记录构造路径都会设置 shape 的
  运行期不变量，去掉热路径的 `sh == NULL` 检查（仍保留越界检查与冷错误路径）；
- 相对前一版 stage2 编译器 min/median 约 96%；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过；
  bench 对 stage0 min/median 23%/24%，guardrail PASS。

## perf: 局部/作用域读取与 len 冷路径拆分

- `runtime/nbrt.h`:
  - `nbx_len_i` / `nbx_lget` / `nbx_lset_ro` / `nbx_sget` 的错误分支提取为
    cold noinline 辅助（`nbx_len_i_fail` / `nbx_lget_fail` /
    `nbx_lset_ro_fail` / `nbx_sget_fail`）；
  - `nbx_panic_slot_name` 标记 `NBX_NORETURN`；
  - 相对前一版 stage2 编译器 median 约 95%；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过；
  bench 对 stage0 min/median 23%/24%，guardrail PASS。

## stage2 静态化：parser 可选节点 helper

- `stage2/parser.mud`: `__parse_match_guard` 与 `__parse_return_value`
  补全返回类型 `record[k:str]?`（null 表示无 guard/无返回值）；
- 注解覆盖率升至 **532/632 (84.2%)**，parser 剩余 13 项；
- fixpoint PASS（2529177 bytes），tests/run 140 + tests/v4 177 通过。

## stage2 静态化：parser 表达式节点与二元层级

- `stage2/parser.mud`:
  - `__compare` / `__unary` / `__logical` / `__assign` / `__expr_stmt`
    补全具体 AST 节点返回类型；
  - `__parse_expr` 与 `__parse_bitor` / `__parse_bitxor` /
    `__parse_bitand` / `__parse_shift` / `__parse_add` / `__parse_mul`
    标注返回 `record[k:str]`；
  - match guard、return 可选值、赋值目标 recv 访问提取到未标注 helper
    (`__parse_match_guard` / `__parse_return_value` /
    `__assign_target_recv`)，避开严格异构 record 检查；
- 注解覆盖率升至 **530/632 (83.9%)**，parser 剩余 15 项；
- fixpoint PASS（2529177 bytes，生成 C 体积不变），tests/run 140 +
  tests/v4 177 通过。

## stage2 静态化：parser 块/if/while 与 lambda body

- `stage2/parser.mud`:
  - `__parse_block` / `__parse_block_no_scope` 补全 Block 节点返回类型；
  - `__if` / `__parse_if` / `__while` / `__parse_while` 补全具体节点类型，
    then/body 使用精确 Block 形状；
  - `__for` / `__parse_for` / `__lambda` / `__parse_lambda` 的 body 类型
    同步为精确 Block；
  - else 分支分派提取到未标注 helper `__parse_if_els`，避免异构 AST
    节点在本地 nullable 变量处触发严格 record 形状冲突；
- 注解覆盖率升至 **518/629 (82.4%)**，parser 剩余 24 项；
- fixpoint PASS（2527631 bytes），tests/run 140 + tests/v4 177 通过。

## stage2 静态化：parser for 解析入口

- `stage2/parser.mud`: `__parse_for` 补全 For 节点返回类型（含完整
  `arr<Type>?` 字段与具体子节点类型）；
- 注解覆盖率升至 **512/628 (81.5%)**，parser 剩余 29 项；
- `tests/bootstrap_new.py` fixpoint PASS（2527052 bytes），
  tests/run 140 passed，tests/v4 177 passed。

## perf: 短字符串相等内联比较与文档校正

- `runtime/nbrt.h`: `nb_eq` 对长度 ≤16 的字符串使用内联字节循环，
  避免短标识符/关键字/字段名频繁调用 `memcmp`；
- 文档修正 `tools/check_static.py` 覆盖率 **511/628 (81.4%)**；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过；
  bench 对 stage0 min/median 23%，guardrail PASS。

## perf: stage2 string.format 跳过重复模板校验

- `stage2/std/core/string.mud`: format 先转换实参并调用 `__fmt_fast`，
  成功直接返回；失败再走原通用路径做校验与 panic（错误文本与行号保持
  不变，源码行数对齐）；
- 相对前一版 stage2 编译器 min/median 90%/94%，生成 C 体积略降
  （2527053 → 2526826）；
- 重新封存 seed（SAME:0）并刷新 golden；tests 140 + 177 通过；
  bench 对 stage0 min/median 24%，guardrail PASS。

## perf: 字段查找快路径与冷路径拆分

- `runtime/nbrt.h`:
  - `nb_field_c` 将类型/键长/空键校验合并进单一快路径，缓存命中直接按
    长度与名称指针/字节比较返回；
  - 缓存未命中与错误分支提取为 cold noinline 的 `nbx_field_c_lookup` /
    `nbx_field_c_fail`；`nbx_panic_no_field` 标记 `NBX_NORETURN`；
- 相对前一版 stage2 编译器 median 约 97%；bench 对 stage0 min/median
  25%/23%，guardrail PASS；重新封存 seed（SAME:0）并刷新 golden。

## perf: 字段读取/下标访问合并快路径

- `runtime/nbrt.h`:
  - `nbx_rec_at` 合并 tag 与 shape 越界判断为单一快路径；
  - `nb_at` / `nbx_at_i` 将错误分支抽取为 cold noinline
    `nbx_at_fail` / `nbx_at_i_fail`，数组优先、无符号越界判断；
- 相对前一版 stage2 编译器 median 约 97–98%；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0），刷新 golden modules/shapes；
- tests 140 + 177 通过；bench 对 stage0 min/median 25%，guardrail PASS。

## perf: 字段读取错误路径冷处理

- `runtime/nbrt.h`: 新增 `NBX_NOINLINE`，`nbx_rec_at` 的错误分支提取到
  cold noinline 辅助 `nbx_rec_at_fail`，缩小热路径内联代码；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0），刷新 golden modules/shapes；
- tests 140 + 177 通过，bench 约 23–24% guardrail PASS。

## perf: 同 tag 相等快路径与 format 单次扫描

- `runtime/nbrt.h`: `nb_eq` 增加同 tag 快速分派（int/str/float/null），
  避免字符串比较走引用/数值检查；
- `runtime/nbrt_value.c`: `nb_format_fast` 优先处理 `"{}"`，并将
  占位符 `{`/`}` 的查找合并为一次，减少重复 memchr；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0），刷新 golden modules/shapes；
- tests 140 + 177 通过，bench 约 24–25% guardrail PASS。

## perf: 字符串相等与其他比较热路径

- `runtime/nbrt.h`: `nb_eq` 将引用检查移到字符串/数字快路径之后，
  字符串相等先判长度再判对象/字节指针同一性；`nb_at` 越界检查用无符号比较；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0），刷新 golden modules/shapes；
- 140 + 177 tests 通过；bench stage2 相对 stage0 min/median **23%**，
  guardrail PASS。

## perf: runtime 热路径优化与 stage2 剖析入口

- `tools/prof.py` 新增 `--source` / `--include`，可直接构建并剖析
  `stage2/nblc.mud`（winsample 模式此前验证可用）；
- stage2 剖析热点：`nbx_rec_at` 14.2%、`nb_eq` 6.0%、`nb_at` 4.9%；
- `runtime/nbrt.h`：`nb_eq` 将 int==int 快路径提到引用检查前；
  `nb_at` 数组分支优先；`nbx_rec_at` / `nbx_rec_set_at` 用无符号比较合并
  负索引与越界检查；
- 重新封存 `stage1b/seed/nblc.c`（SAME:0），刷新 golden `modules/shapes`；
- `tools/bench.py --reps 3 --release --baseline stage0/nblc.py --guardrail 25`
  min/median **24%**，**guardrail PASS**。

## docs: 更新 stage2 注解覆盖率

- `tools/check_static.py` 最新统计：?；parser 剩余未注解已降至 30 项；
- 记录严格 record 形状仍阻塞剩余异构 AST 解析链。

## stage2 静态化：parser let/var/for 构造器

- stage2/parser: `__let`、`__var`、`__for` 返回类型补全，`types` 字段使用
  完整 `arr<Type>?` 类型以匹配 `__parse_optional_typeset` / `__parse_typeset`；
- `tests/bootstrap_new.py` fixpoint PASS（2525255 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser lambda 解析入口

- stage2/parser: `__parse_lambda` 补全 Lambda 节点返回类型；局部 `params`
  使用 `vec<Param>`、`ret_types` 使用 `arr<Type>?`，`__lambda` 构造器的
  `ret_types` 字段同步完整 Type 类型；
- `tests/bootstrap_new.py` fixpoint PASS（2525438 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser 参数与 lambda 参数列表

- stage2/parser: `__param` 的 `types` 字段使用完整 Type 记录类型，
  `__parse_lambda_params` 返回 `vec<Param>`（局部容器同步标注），
  `__lambda` 构造器的 params 字段同步完整 Type 类型；
- `tests/bootstrap_new.py` fixpoint PASS（2525438 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## docs: 记录静态化覆盖率检查工具

- README 工具列表与 v4 重写计划补充 `tools/check_static.py`；
- 记录当前 stage2 注解覆盖率 505/628 (80.4%)。

## tools: stage2 注解覆盖率检查

- 新增 `tools/check_static.py`：跳过注释/字符串扫描 `stage2` 与
  `stage2/std/core` 的 `lmb` 函数，统计返回/参数注解覆盖率并列出未注解
  函数；对设计性异构/泛型区域（parser、emit_c 动态边界、vec/map/option、
  string.to_string、io.read_byte）做 allowlist，其余文件出现漏标会失败；
- 当前覆盖率：**505/628 (80.4%)**；diag/lexer/typecheck/lower/modules/nblc/
  tc/fs 全部完成，parser 113/149，emit_c 16/17。

## docs: 更新 parser 剩余注解计数

- 记录 parser 剩余未注解 36 项（异构 AST 构造器与表达式/语句解析链）；
- 记录严格 record 形状检查阻止 `record[k:str]` 近似注解的验证结论。

## stage2 静态化：parser match/return 解析入口

- stage2/parser: `__parse_match` 返回 Match 节点 record，`__parse_return`
  返回 Return 节点 record；
- `tests/bootstrap_new.py` fixpoint PASS（2525438 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser 调用/类型/字面量解析入口

- stage2/parser: 标注 `__call`、`__parse_type`、`__parse_typeset`、
  `__parse_optional_typeset`、`__parse_arguments`、`__parse_statements`、
  `parse`、`__parse_record_literal`、`__parse_array_literal` 的返回类型
  （Type/Node/Mod AST 记录）；
- `tests/bootstrap_new.py` fixpoint PASS（2525438 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser cast 节点

- stage2/parser: `__cast` 返回类型补全完整 Type 记录形状作为 target 字段类型；
- `tests/bootstrap_new.py` fixpoint PASS（2525438 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser 表达式/类型/语句构造器

- stage2/parser: 标注可通过严格检查的 15 个 AST 构造器：
  `__index_node`、`__field_node`、`__binary`、`__block`、`__arm`、`__match`、
  `__type_node`、`__type_simple`、`__lambda`、`__recfield`、`__record`、
  `__array`、`__return`（以及已标注的绑定/导入构造器）；
- 其余构造器（unary/logical/compare/if/while/for/param/cast/let/var/assign/
  expr_stmt）因调用方精确 record 形状/可空参数检查暂未标注；
- `tests/bootstrap_new.py` fixpoint PASS（2525438 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser FFI 绑定节点构造器

- stage2/parser: 标注 `__bind_value`、`__bind_field`、`__bind_field_set`、
  `__bind_deref`、`__bind_deref_set`、`__bind_alloc`、`__import_node`
  七个绑定/导入 AST 构造器的具体 record 返回类型；
- `tests/bootstrap_new.py` fixpoint PASS（2525508 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## docs: emit_c 完成后复核全量验证

- `tests/bootstrap_new.py` fixpoint PASS（2525508 bytes）；
- `tests/v4/run.py stage2/bin/nblc1.exe` 177 项全部通过；
- stage1b seed 自编译产物与 `stage1b/seed/nblc.c` 一致（SAME:0）。

## stage2 静态化：emit_c.generate_c 完成

- stage2/lower: `__finish` 的 init 记录字段形状统一为完整 Fn 记录
  （补 `id/file_id/line/col/params` 默认值），使 `__emit_function` 可直接
  接收 `module.init`，不再需要动态 wrapper；
- stage2/emit_c: 将导出 lambda 的标量 ABI 包装生成块抽到未标注 helper
  `__emit_typed_export`（异构 AST 访问集中在此），`generate_c` 补全
  order<arr<Module>>、lowered<arr<Module>>、search_paths/lib_mode 与返回
  record[text, links, header] 类型；`__emit_ir` 等 Init 类型同步；
- 至此 stage2 `emit_c` 模块所有函数已完成注解；全编译器仅剩 parser 的 68 项；
- `tests/bootstrap_new.py` fixpoint PASS（2525508 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## docs: 复核 v4 全集与 seed，记录 parser 注解阻塞

- 复核 `tests/v4/run.py stage2/bin/nblc1.exe`：177 项全部通过；
- 复核 stage1b seed 自编译与 `stage1b/seed/nblc.c` 逐字节一致（SAME:0）；
- 记录 parser AST 构造函数的异构子节点精确 record 形状阻塞（严格调用检查）。

## docs: 记录 emit_c 注解调查结论

- 记录 `emit_c.generate_c` 注解阻塞点：`lowered` 参数类型标注触发未定位严格
  mismatch；运行时 tag-cast 访问 AST 会令自编译 C 增大 ~6.5 KB，暂不采用；
  stage2 剩余未注解仅 parser（68）与 generate_c（1）。

## docs: 更新阶段状态（modules/nblc 全量完成）

- 记录 `nblc`、`modules`、`tc` 全部函数已完成注解；
- 明确剩余未注解仅剩 `parser` 68 项与 `emit_c.generate_c` 1 项，受异构
  AST 节点/递归字段阻塞。

## stage2 静态化：modules 扫描闭包

- stage2/modules: `visit` 补全参数与返回 Module 类型（existing 通过局部
  非空判断收窄），`dfs` 补全 Module 参数与 null 返回；模块依赖定位改用
  局部非空收窄后的 record，避免可空字段访问；
- modules 模块所有实际函数均已完成注解；
- `tests/bootstrap_new.py` fixpoint PASS（2525901 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：nblc 前端入口

- stage2/nblc.mud: `run_frontend` 补全 `(str, arr<str>, int, int)` 参数与
  `record[order:arr<Module>, entry:Module, types:Summary]` 返回类型；入口改为
  `let entry = if ...` 直接取非空 Module，`nblc` 模块全部函数均已完成注解；
- `tests/bootstrap_new.py` fixpoint PASS（2525136 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：modules Module/Graph 记录

- stage2/modules: `dep_infos` 从“依赖名 → module 记录（递归类型）”改为
  “依赖名 → path 判重键”，resolve/validate 通过 `graph.by_key` 取回模块；
  `resolve_module` 改为非空 `str`（空串表示未找到）；init 时给 `ast`
  一个空模块记录占位，避免可空 AST；
- 标注 `module_info`（完整 Module 记录返回）、`scan_top_level(info<Module>)`、
  `validate_module(info<Module>, name_to_info<map<str,Module>>)`、`scan`
  （返回 Graph 记录）、`resolve`（arr<Module>）、`require_entry`
  （Module）、`validate(graph, order, entry)`；
- `tests/bootstrap_new.py` fixpoint PASS（2525240 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：tc 驱动入口

- stage2/tc.mud: `main` 补全 `null` 返回；`source` 改用空串哨兵替代 null，
  `includes` 使用 `vec<str>`；stage1b 与 stage2 编译器生成的 C 一致；
- `tests/bootstrap_new.py` fixpoint PASS（2527573 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## docs: 复核全量回归并更新进度

- 复核 `tests/v4/run.py stage2/bin/nblc1.exe`：177 项全部通过；
- 复核 stage1b seed 自编译产物与 `stage1b/seed/nblc.c` 逐字节一致（SAME:0）；
- 更新计划文档：string 仅剩 `to_string`，io 仅剩 `read_byte`。

## stage2 静态化：string.format 与 io.say/print

- stage2/std/core/string: `format` 补全 `(str, args) -> str`（args 保持动态
  数组，接受任意值数组）；
- stage2/std/core/io: `say` / `print` 补全 `null` 返回（参数 x 保持动态，
  接受任意值）；
- `tests/bootstrap_new.py` fixpoint PASS（2527573 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## docs: 更新 stage2 静态化进度

- 记录 lower 全量函数及 st/ctx 参数类型化完成、fs 全部标注、string/io
  仅剩多态/动态签名，以及 vec/map/option 的泛型阻塞。

## stage2 静态化：lower 全量 FnCtx 参数

- stage2/lower: 所有以 `ctx` 为参数的函数统一标注完整 FnCtx record 类型
  （Entry/Frame/scopes/loops/saves/statics/decls 等全部具体化）；
- `tests/bootstrap_new.py` fixpoint PASS（2527573 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 全量 Lowerer 参数

- stage2/lower: 所有以 `st` 为参数的函数统一标注完整 Lowerer record 类型；
  `Entry.fn_specs` 与 `Lowerer.last_specs` 改为非空 `map<str,str>`
  （共享 `__empty_specs` 表示无特化），`__lower_module` / `__spec_target`
  改用 `map.len(...) > 0` / `== 0` 判断；修正 `export_specs` 为三层嵌套
  `map<str,map<str,map<str,str>>>`；
- `tests/bootstrap_new.py` fixpoint PASS（2527573 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower Lowerer 记录与模块元数据拆分

- stage2/lower: `__lowerer` 的行内 `module` 字段拆成
  `module_name` / `module_file_id` / `module_exports`，异构 AST 语句数组改由
  `__lower_module(st, stmts)` 单独传入，避开无法静态表达的参数类型；
  `__lowerer` 补全完整 Lowerer record 返回类型与全部共享 map 参数类型；
  `lower()` 的 export map 局部变量补全具体类型；
- 至此 stage2 `lower` 模块所有函数均有返回/参数注解；
- `tests/bootstrap_new.py` fixpoint PASS（2527484 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## docs: 更新 v4 重写计划当前状态

- 记录 stage2 静态化进展（diag/lexer/typecheck 全量、lower 仅剩 `__lowerer`、
  modules/string/io/fs 进展）、177 项 v4 回归通过、stage2 编译耗时与 stage1b
  基本持平，以及剩余阻塞（泛型、sum type/enum、AST 统一节点）。

## stage2 静态化：lower lambda 降级统一返回

- stage2/lower: `__lower_lambda_one` 改为统一返回
  `record[id:int, value:Atom]`（`make_closure=0` 时 `value` 用 `__zero_atom`），
  `forced` 参数改为非空 `arr<str>`（空数组表示无强制类型），
  `make_closure` 参数标注 `int`；`__lower_lambda` 补全 Atom 返回类型并读取
  `base.id` / `base.value`；`__spec_make` / `__lower_lambda` 调用点同步；
- `tests/bootstrap_new.py` fixpoint PASS（2528972 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：modules 校验与顶层扫描

- stage2/modules: `scan_top_level`（返回 int）、其内部 `__err` / `__scan_export`
  / `__scan_c` / `__scan_binding`（返回 null）；`__walk_collect`（null）、
  `validate_module` / `validate`（int）补全返回类型；
- `tests/bootstrap_new.py` fixpoint PASS（2528212 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 特化目标

- stage2/lower: `__spec_target` 补全可空 `str?` 返回类型；
- `tests/bootstrap_new.py` fixpoint PASS（2528212 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 模块降级与 imp 非空

- stage2/lower: `Entry.imp` 从 `str?` 改为非空 `str`（空串表示无 import），
  `__declare` / `__frame_declare` / 调用点同步调整；`__module_of` 补全
  `record[found:int, module:str]` 返回；
- 标注 `__simple_expr_ty`（int）、`__spec_make`（int）、`__emit_here` /
  `__walk_node` / `__walk_list`（null）、`__make_glue`（glue/wrap/arity
  record）、`__value_getter`（str）、`__index_bindings`（map<str,int>）、
  `__lower_module`（完整 lowered module record）、`lower`（arr<module record>）；
- `tests/bootstrap_new.py` fixpoint PASS（2528212 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 直调目标与静态类型名

- stage2/lower: `__direct_glue` / `__direct_sym` / `__direct_fn` 补全
  可空 `str?` 返回，`__static_type_name` 补全 `str` 返回；
- `tests/bootstrap_new.py` fixpoint PASS（2527913 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 控制流/调用返回类型

- stage2/lower: 增加模块级空记录占位 `__zero_atom` / `__zero_scope` /
  `__zero_cap`（仅作非空初始值、不被修改），让 `__lower_call`、
  `__lower_block`、`__lower_if`、`__lower_match` 补全 Atom record 返回类型；
  `if` / `match` 的可选分支改用 `has_else` / `has_guard` 标志；
- `tests/bootstrap_new.py` fixpoint PASS（2527913 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 语句/控制流/字面量返回类型

- stage2/lower: `__lower_stmt` / `__lower_assign` 补全 `null` 返回（panic
  兜底后显式返回）；`__lower_while` / `__lower_for` / `__lower_record` /
  `__lower_array` / `__lower_bind_func` 补全 Atom record 返回类型；
- `__lower_call` / `__lower_block` / `__lower_if` / `__lower_match` 因可空
  局部状态暂保持未标注，避免引入 dummy record 运行期分配；
- `tests/bootstrap_new.py` fixpoint PASS（2525906 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower shape 非空与表达式返回

- stage2/lower: `Entry.shape` 从 `arr<str>?` 改为非空 `arr<str>`（空数组表示
  无已知形状），`__entry` / `__frame_declare` / `__lookup` / `__lower_stmt`
  与字段定址处统一用空数组和 `array.len(...) > 0` 判断；
- `__lower_expr_box` / `__lower_typed` 补全 Atom record 返回类型；
- `tests/bootstrap_new.py` fixpoint PASS（2525864 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower lookup 非空 Entry

- stage2/lower: `__lookup` 返回记录改为 `record[found:int, entry:Entry, depth:int]`，
  未命中时返回 `found=0` 和全默认空 Entry，不再把 `entry` 标成可空；
  所有调用点从 `entry is null` 改为 `found == 0/1`；`__resolve_symbol`
  同步更新返回类型；
- `tests/bootstrap_new.py` fixpoint PASS（2525596 bytes，明显下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：typecheck 剩余入口返回类型

- stage2/typecheck: `__make_sig`、`__option_call`、`__call`、`__lambda`
  补全 `int` 返回类型；typecheck 模块所有函数现在都有返回注解；
- `tests/bootstrap_new.py` fixpoint PASS（2530074 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：typecheck 全量 Ctx 参数

- stage2/typecheck: 所有带 `ctx` 的检查函数统一标注
  `record[scopes:vec<map<str,int>>, ret:int]`；`__err` 实际不使用 ctx，
  保留动态参数以继续接受 `null`；
- `tests/bootstrap_new.py` fixpoint PASS（2530074 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：typecheck 全量 State 参数

- stage2/typecheck: 所有以 `st` 为参数的函数统一标注完整 State record；
  `Node.allowed` 改为始终非空的 `arr<arr<int>>`（空数组表示无允许集合），
  `__make_sig` 使用 `vec<arr<int>>`，`__call` 去掉可空局部判断；
  `__option_call` 的 `dnode` / `fnode` 用空 Node 记录初始化，避免可空局部
  赋值问题；`__summary` / `__resolve` / `__kind` / `__node` 同步使用 State；
- `tests/bootstrap_new.py` fixpoint PASS（2530074 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：typecheck State 记录

- stage2/typecheck: 为 `__state` 声明完整 State record 类型（类型节点表、
  错误/硬错误、模块 tid、调用/自动特化记录、规则、模块范围、pending_fields、
  统计等）；`checks.allowed` 改为始终非空 `arr<int>`，空数组表示无允许集合，
  `__defer_check` 与 `analyze` 的检查逻辑相应调整，避免可空收窄阻塞；
- `tests/bootstrap_new.py` fixpoint PASS（2541352 bytes，较上批明显下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 逃逸扫描辅助

- stage2/lower: `__scan_escape` 补全 `null` 返回，`__name_escapes` 补全
  `int` 返回；
- `tests/bootstrap_new.py` fixpoint PASS（2549833 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 声明/符号/加载/跳转

- stage2/lower: 标注 `__declare`（返回 Entry）、`__resolve_symbol`、
  `__load_entry`（返回 Atom record）、`__jump_loop`，复用 Frame/FnCtx/Entry
  具名类型；
- `tests/bootstrap_new.py` fixpoint PASS（2549833 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower capture/scope/ctx 辅助

- stage2/lower: 继续应用 Entry/Frame/FnCtx 类型，标注 `__capture`、
  `__capture_end`、`__replay`、`__table`、`__local_scope`、`__stack_scope`、
  `__field_cache`、`__literal`、`__shape`、`__scope_enter`、`__lookup`；
  capture 记录与 lookup 返回记录（含可空 Entry）也都具名类型化；
- `tests/bootstrap_new.py` fixpoint PASS（2550614 bytes，继续下降），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower Entry/Frame/Ctx 基础

- stage2/lower: 定义并应用完整的 Entry / Frame / FnCtx record 类型，
  标注 `__entry`、`__frame_new`、`__frame_declare`、`__ctx_new`、`__emit`、
  `__new_temp`、`__new_argv_slot`、`__new_save`、`__new_label`、`__top_frame`；
  `__frame_declare` 的 `local` 明确为 `str?`；
- `tests/bootstrap_new.py` fixpoint PASS（2551316 bytes，较上批下降约 4.5 KB），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower 特化选择

- stage2/lower: `__spec_pick` 补全 `specs: map<str,str>` 与可空 `str?`
  返回类型；
- 验证 `tests/v4/run.py stage2/bin/nblc1.exe`：177 项全部通过；
- `tests/bootstrap_new.py` fixpoint PASS（2555898 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower buffer record 与返回转换

- stage2/lower: FFI 参数收集的 `buffer` 从可空 record 改为始终非空的
  `record[kind, buf, extra]`（空 `kind` 表示无 buffer），避免内层字段访问
  触发可空收窄缺口；
- `__return_conversion` 补全 `indent`/`call`/`ret`/`symbol` 与 `buffer`
  参数及 `vec<str>` 返回类型；`__value_getter` 传入空 buffer record；
- `tests/bootstrap_new.py` fixpoint PASS（2555898 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parser AST 列表格式器与 lower 标注辅助

- stage2/parser: `__fmt_list`、`__fmt_stmts`、`__fmt_arms`、`__fmt_params`、
  `__fmt_fields` 补全 `str` 返回与 `arr<str>` 局部缓冲类型；
- stage2/lower: `__ann_scalar_ty` 补全 `int` 返回；
- `tests/bootstrap_new.py` fixpoint PASS（2555239 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：typecheck 节点访问

- stage2/typecheck: `__kind` 补全 `str` 返回；`__node` 补全具体类型节点
  record 返回与局部类型（含 `allowed: arr<int>?`）；
- `tests/bootstrap_new.py` fixpoint PASS（2555239 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower FFI glue 辅助

- stage2/lower: 给 `__glue_c_args`（返回含 `lines`/`args`/`handles` 与可空
  `buffer` record 的具体形状）、`__value_conversion`、`__bind_func_glue`、
  `__bind_op_glue`、`__emit_glue` 补全参数与返回类型；
- `__return_conversion` 仍保持未标注：可空 record 字段在 `is null` 早退后
  的收窄尚未实现；
- `tests/bootstrap_new.py` fixpoint PASS（2555293 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string 内部 len/at

- stage2/std/core/string: 内部 `len(str) -> int` 与 `at(str, int) -> int`
  补全具体类型；
- `tests/bootstrap_new.py` fixpoint PASS（2555232 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：parse_int、parser token 返回、typecheck defer

- stage2/std/core/string: `parse_int(s: str) -> int` 补全类型；末尾尾 `if`
  改为写入 `out<int>` 后返回，绕开严格 flow 对尾 if 的落空误判；
- stage2/parser: `__eat_text` 返回类型补全为可空 Token record；
- stage2/typecheck: `__defer_check` 补全 `tid<int>`、`what<str>`、
  `allowed<arr<int>?>` 与 null 返回；
- `tests/bootstrap_new.py` fixpoint PASS（2555210 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：map 哈希与槽位辅助

- stage2/std/core/map: `__make_slots(cap: int) -> arr<int>` 与
  `__hash_str(s: str) -> int` 补全具体类型；
- `tests/bootstrap_new.py` fixpoint PASS（2555058 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string Option 解析入口

- stage2/std/core/string: `parse_int_opt` / `parse_float_opt` 补全
  `(str) -> Option<int>` / `Option<float>` 返回类型；
- `tests/bootstrap_new.py` fixpoint PASS（2555031 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：typecheck 摘要与 lower 导出查找

- stage2/typecheck: 给 `__summary` 与对外 `analyze` 补全返回 record 的具体
  字段类型（计数、`hard_lines` / `error_lines`、`auto_types`、`field_types`）；
- stage2/lower: 给 `__export_at` 补全 `(arr<str>, str) -> int`；
- `tests/bootstrap_new.py` fixpoint PASS（2555031 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：Option 返回值

- stage2/std/core/string: 引入 `std/core/option`，`find_opt` / `rfind_opt` /
  `split_once` 改用 `option.none()` / `option.some()` 并补全
  `Option<int>` / `Option<arr<str>>` 返回类型；
- stage2/std/core/io: `read_byte_opt` / `read_line_opt` 补全
  `Option<int>` / `Option<str>`；
- stage2/std/core/fs: `read_file_opt` 补全 `Option<str>`；
- `tests/bootstrap_new.py` fixpoint PASS（2555031 bytes；因 string/io/fs
  依赖 `std/core/option`，stage2 产物包含 option 模块），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string slice

- stage2/std/core/string: 给 `slice` 补全 `(str, int, int) -> str` 类型；
- 记录严格返回推断缺口：`parse_int` 在尾 `if` 同时 `return` 且前面有
  `while`/`panic` 时被误判为可能落空返回 null，暂保持未标注；
- `tests/bootstrap_new.py` fixpoint PASS（2530845 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string replace/pad/int

- stage2/std/core/string: 给 `replace`、`repeat`、`pad_left`、`pad_right`、
  `__int_to_string` 补全 `str`/`int` 参数与返回类型，以及 `arr<str>` 局部容器；
- `tests/bootstrap_new.py` fixpoint PASS（2530791 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string find/rfind/lines/split

- stage2/std/core/string: 给 `find`、`rfind`、`lines`、`split_whitespace`、
  `splitn`、`replace_first` 补全具体参数/返回类型与内部容器类型；
- `tests/bootstrap_new.py` fixpoint PASS（2530639 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string 查找/大小写/字节

- stage2/std/core/string: 给 `starts_with`、`ends_with`、`trim`、`contains`、
  `trim_start`、`trim_end`、`remove_prefix`、`remove_suffix`、`to_upper`、
  `to_lower`、`count`、`chars`、`bytes` 补全 `str`/`int`/`arr<str>`/`arr<int>`
  参数与返回类型，并给内部 `__len`/`__at` 调用结果补上具体局部类型；
- `tests/bootstrap_new.py` fixpoint PASS（2530500 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：string 谓词与裁剪/切分

- stage2/std/core/string: 给 `character_code`、`__split_count`、`split`、
  `__is_space`、`is_empty`、`__char_in`、`trim_start_chars` / `trim_end_chars` /
  `trim_chars`、`reverse`、`split_at`、`byte_at`、`char_at` 与
  `is_digit/is_alpha/is_alnum/is_ascii/is_lower/is_upper/is_whitespace`
  补全 `str`/`int`/`arr<str>`/`arr<int>` 参数与返回类型；
- `parse_int` 仍保持未标注：带 `panic` 分支的严格返回推断仍是缺口；
- `tests/bootstrap_new.py` fixpoint PASS（2530500 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## stage2 静态化：lower/typecheck/io/fs

- stage2/lower: 给 `__c_of` / `__ir_of` 补全 Atom 记录参数与 str 返回注解；
- stage2/typecheck: 作用域子系统 `__ctx` / `__push_scope` / `__pop_scope` /
  `__scope_top` / `__declare` / `__lookup` 补全具体 record、`map<str,int>`
  与 `str` 返回类型；
- stage2/std/core/io: `read_line`（`str?`，显式 return）、`read_all`、`write`
  补全参数/返回注解与局部容器类型；`read_byte`/`read_byte_opt` 等动态
  签名保持不变；
- stage2/std/core/fs: `read_file` / `write_file` / `append_file` / `copy_file` /
  `read_lines` / `write_lines` 补全具体类型；
- `tests/bootstrap_new.py` fixpoint PASS（2530350 bytes），
  `tests/run.py --nblc stage2/bin/nblc1.exe` 140 passed。

## v4 编辑器扩展 0.2.1

- 类型标注尖括号 `<` `>` 现在有独立 scope
  `punctuation.definition.type.begin/end.nblang`，并支持嵌套泛型
  （`vec<int>` / `Option<vec<int>>` / `record[...]` / `fn(...) -> ...`）与
  类型转换 `expr<T>`；
- 重新打包 `editors/nblang-0.2.1.vsix`，移除 0.2.0。

## v4 编辑器扩展 0.2.0

- VS Code 扩展升级到 v4 语法高亮：新增类型名 `support.type.nblang`、
  `?` 标点、`v4.mud` 示例与类型标注扫描校验；
- `tests/check.py` 改用支持 v4 的 stage1b 编译器解析示例；
- 重新打包 `editors/nblang-0.2.0.vsix`，移除旧 `nblang-0.1.0.vsix`。

## v4.0 批次：stage2 lower 表达式/临时变量 helper 标注

- `stage2/lower.mud` 的 `__lower_expr`、`__emit_temp`、
  `__lower_compare_vals`、`__lower_compare`、`__lower_logical`、
  `__block_tail` 标注 Atom record 返回类型；
- `tests/bootstrap_new.py` 固定点 PASS（2530097 bytes）。

## v4.0 批次：修复 stage2 负数模式 token 字段

- `stage2/parser.mud` 的模式解析中 `num.value` 改为 typed token 字段
  `num.ival` / `num.fval`，修复 stage2 下负字面量 match 模式 panic；
- 新增 v4 回归 `match_neg_literal`；
- `tests/bootstrap_new.py` 固定点 PASS（2530164 bytes）。

## v4.0 批次：stage2 parser 语句/复合表达式解析入口标注

- `stage2/parser.mud` 的 `__parse_block/__parse_block_no_scope/__parse_if/
  __parse_while/__parse_for/__parse_match/__parse_return/__parse_array_literal/
  __parse_record_literal` 参数改为 typed parser state；
- `tests/bootstrap_new.py` 固定点 PASS（2530386 bytes）。

## v4.0 批次：stage2 parser c_bind 解析全量标注

- `stage2/parser.mud` 的 `__bind_func`、`__parse_c_bind_func/value/field/
  deref/alloc`、`__validate_bind_func`、`__check_c_symbol/type/field` 改为 typed
  parser state / token + 具体绑定节点 record 返回；
- `tests/bootstrap_new.py` 固定点 PASS（2530386 bytes）。

## v4.0 批次：stage2 parser break/directive/整数检查标注

- `stage2/parser.mud` 的 `__parse_break_continue`、`__parse_module_directive`、
  `__check_assign_target`、`__check_int_literals` 使用 typed parser state 与
  具体返回/参数类型；
- `tests/bootstrap_new.py` 固定点 PASS（2530344 bytes）。

## v4.0 批次：stage2 typecheck __analyze_module 返回标注

- `stage2/typecheck.mud` 的 `__analyze_module` 返回类型补 `<null>`；
- `tests/bootstrap_new.py` 固定点 PASS（2530505 bytes）。

## v4.0 批次：stage2 typecheck 调用/容器/流程分析入口标注

- `stage2/typecheck.mud` 的 `__solve_rules/__pos_key/__rec_field_type/
  __elem_type/__map_new_type/__map_call/__rec_field_index/__record_call/
  __is_arr_kind/__array_call/__type_call/__string_call/__vec_new_type/
  __vec_elem/__vec_check/__vec_call/__mod_args_type/__io_call/__fs_call/
  __gc_call/__if/__while/__for/__match/__block/__block_inner/__fully/
  __fully_d` 增加 `<int>/<str>/<null>/<vec<int>>/arr<int>` 标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530505 bytes）。

## v4.0 批次：stage2 typecheck 表达式/语句分析入口标注

- `stage2/typecheck.mud` 的 `__predeclare`、`__expr`、`__binary`、`__unary`、
  `__compare`、`__index`、`__field`、`__record`、`__array`、`__stmt` 增加
  `<int>/<null>` 返回标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530241 bytes）。

## v4.0 批次：stage2 lower 绑定元数/符号 helper 标注

- `stage2/lower.mud` 的 `__bind_arity`、`__bind_who`、`__glue_arity`、
  `__is_close_like` 改为 v4 显式返回/参数标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530241 bytes）。

## v4.0 批次：stage2 lower 块/match/类型 helper 标注

- `stage2/lower.mud` 的 `__is_block_tail`、`__prefix_len`、
  `__match_condition`（`str?`）、`__type_name_of`、`__all_value_params`、
  `__pos_key`、`__node_before` 改为 v4 显式标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530241 bytes）。

## v4.0 批次：stage2 lower 追加/算术 helper 标注

- `stage2/lower.mud` 的 `__append_vec`、`__builtin_arity`、
  `__builtin_ret_ty` 改为 v4 标注（nullable symbol 用 `str?`）；
- `tests/bootstrap_new.py` 固定点 PASS（2530133 bytes）。

## v4.0 批次：stage2 lower 运算符 helper 标注

- `stage2/lower.mud` 的 `__unary_c/__unary_ir/__binary_c/__binary_ir/
  __compare_c/__compare_ir` 改为 `<str>` 标注；`__ctx_new` 参数 `<str>`；
  panic 后补不可达 `""`；
- `tests/bootstrap_new.py` 固定点 PASS（2529939 bytes）。

## v4.0 批次：stage2 emit_c runtime header helper 标注

- `stage2/emit_c.mud` 的 `__find_runtime_header` 改用空串哨兵并标注返回
  `str`；`__runtime_sections` 标注参数与 `record[includes,decls]` 返回；
- `tests/bootstrap_new.py` 固定点 PASS（2529451 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 lower/emit_c 中间表示记录类型化

- `stage2/lower.mud` 的 `__finish`/`__fn_record` 标注具体 fn/init record 类型；
- `stage2/emit_c.mud` 的 `__emit_function/__sorted_fns/__emit_ir/
  generate_ir/__file_names/__links/__entry_mangled` 标注 fn/module record
  类型；`__sorted_fns` 改为复制数组后原地插入排序；
- `tests/bootstrap_new.py` 固定点 PASS（2529464 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 emit_c typed_assigns 标注

- `stage2/emit_c.mud` 的 `__typed_assigns` 增加 `vec<str> -> str` 标注；
- 注：emit_c 其他处理动态 lowered/module record 的函数仍需统一记录类型后再标注；
  `tests/bootstrap_new.py` 固定点 PASS（2532441 bytes）。

## v4.0 批次：stage2 parser AST 格式化函数标注

- `stage2/parser.mud` 的 `__debug_float`、`__fmt*`、`format_ast` 增加 `<str>`
  返回与参数标注；panic 后补不可达 `""` 以满足返回类型；
- `tests/bootstrap_new.py` 固定点 PASS（2532441 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 parser AST 构造器参数标注

- `stage2/parser.mud` 的表达式/语句/绑定 AST 构造器补充 typed token 与具体
  string/int 参数标注（保留动态子节点参数待 AST 统一）；
- `tests/bootstrap_new.py` 固定点 PASS（2532247 bytes）。

## v4.0 批次：stage2 parser 计数/role helper 标注

- `stage2/parser.mud` 的 `__count_in`、`__skip_block_tokens`、
  `__parse_return_role` 增加 `<T>` 标注（typed parser state / token 数组）；
- `tests/bootstrap_new.py` 固定点 PASS（2532085 bytes）。

## v4.0 批次：stage2 typecheck 绑定类型 helper 标注

- `stage2/typecheck.mud` 的 `__ctx` 参数与 `__bind_func_type` / `__bind_type`
  返回类型增加标注；
- `tests/bootstrap_new.py` 固定点 PASS（2532206 bytes）。

## v4.0 批次：stage2 typecheck 兼容/注解解析 helper 标注

- `stage2/typecheck.mud` 的 `__compat`、`__unify_hard`、
  `__ann_type_base`、`__ann_type` 增加 `<int>/<str>` 标注；
- `tests/bootstrap_new.py` 固定点 PASS（2532179 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 typecheck 类型节点构造/查找 helper 标注

- `stage2/typecheck.mud` 的 `__new_node/__resolve/__kind/__node/__var/
  __poly_var/__arr/__option/__fn/__rec/__nullable`、`__bump_mismatch`、
  scope `__push_scope/__pop_scope/__declare/__lookup` 增加标注；
- `__make_sig` 局部 `ret` 补 `<int>` 初值；
- `tests/bootstrap_new.py` 固定点 PASS（2531960 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 typecheck 诊断/统一核心标注

- `stage2/typecheck.mud` 的 `__err/__err_node/__hard/__hard_plain`、
  `__constrain/__check_mask/__need_mask`、`__occurs/__unify/__poison/
  __unify_d/__join/__rule/__set_out` 增加 `<int>/<str>/<null>` 标注；
- `tests/bootstrap_new.py` 固定点 PASS（2531640 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：修复 nullable 变量注解统一顺序

- typecheck Let/Var 带注解时先约束注解类型再约束初值，修复
  `var x<str?> = null` 后赋 `str` 被误报 `null vs str`；
- `stage2/modules.mud` 的 `resolve_module` 启用 `str?` 返回与局部标注；
- stage1b seed 重建（SAME:0）；tests/run 140 passed；
  tests/bootstrap_new.py 固定点 PASS（2530808 bytes）。

## v4.0 批次：stage2 modules 扫描回调标注

- `stage2/modules.mud` 的 `scan_top_level` 内部回调 `__err` /
  `__scan_export` / `__scan_c` / `__scan_binding` 迁移到 v4 参数标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530808 bytes）。

## v4.0 批次：stage2 std/core/gc 新语法标注

- `stage2/std/core/gc.mud` 的 c_bind_func 绑定增加具体函数类型标注
  （`fn() -> null` / `fn(int) -> null` / `fn() -> int`）；
- `tests/bootstrap_new.py` 固定点 PASS（2530672 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 lower 标签/成员 helper 标注

- `stage2/lower.mud` 的 `__vec_has`、`__goto_label`、`__label_line` 改为
  v4 显式标注（nullable 返回使用 `str?`）；
- `tests/bootstrap_new.py` 固定点 PASS（2530672 bytes）。

## v4.0 批次：stage2 parser 叶子 AST 构造器标注

- `stage2/parser.mud` 的叶子节点构造器 `__int/__float/__str/__null/__sym/
  __wild/__break/__continue` 改为 typed token 参数 + 具体 record 返回类型；
- `tests/bootstrap_new.py` 固定点 PASS（2530672 bytes）。

## v4.0 批次：stage2 typecheck 基础谓词标注

- `stage2/typecheck.mud` 的 `__is_ref_kind`、`__kbit`、`__mask_ok`、
  `__mask_name`、`__role_type` 改为 v4 显式 `<T>` 标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530588 bytes）。

## v4.0 批次：stage2 lower 基础 helper 新语法化

- `stage2/lower.mud` 的 C/IR 文本工具、mangle/sanitize、Atom/Temp helper
  迁移到 v4 显式标注（Atom 具体 record 类型）；
- `tests/bootstrap_new.py` 固定点 PASS（2530736 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 emit_c 基础 helper 新语法化

- `stage2/emit_c.mud` 的字符串/前缀/去换行/C 字面量/八进制/成员查找 helper
  迁移到 v4 参数返回标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530581 bytes）。

## v4.0 批次：stage2 parser 类型解析入口标注

- `stage2/parser.mud` 的 `__parse_type` / `__parse_typeset` /
  `__parse_optional_typeset` 参数改为 typed parser state；
- `tests/bootstrap_new.py` 固定点 PASS（2530526 bytes）；
- 注：表达式解析函数因 AST 节点字段异构（rec vs rec）受限于当前类型检查器，
  需要 AST 统一节点表示或枚举后再整体标注。

## v4.0 批次：stage2 parser 词法/角色 helper 新语法化

- `stage2/parser.mud` 的 keyword/role/ASCII/C 名/比较符判定 helper 改为
  v4 显式 `<T>` 标注；
- `tests/bootstrap_new.py` 固定点 PASS（2530526 bytes）。

## v4.0 批次：stage2 parser 核心状态/作用域 helper 新语法化

- `stage2/parser.mud` 的 parser state record、token peek/advance、错误/期望、
  scope、类型扫描入口等 helper 迁移到 v4 显式标注（typed token/state）；
- `tests/bootstrap_new.py` 固定点 PASS（2530385 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 parser token/类型扫描 helper 新语法化

- `stage2/parser.mud` 的 token 文本/描述、类型语法 cursor/扫描函数迁移到
  v4 lambda 标注（typed token / cursor record）；
- `tests/bootstrap_new.py` 固定点 PASS（2530256 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 modules 首批新语法迁移

- `stage2/modules.mud` 的入口名/路径/字符串/token 扫描等 helper 迁移到
  v4 lambda 标注（类型化 token 作为参数）；
- `tests/bootstrap_new.py` 固定点 PASS（2545335 bytes）；stage2/bin/nblc1
  tests/run 140 passed。

## v4.0 批次：stage2 lexer 新语法化

- `stage2/lexer.mud` 全部 lambda/局部变量显式标注，token record 改为具体字段
  `record[kind,file_id,line,col,text,ival,fval,sval,big]`（移除动态 value）；
- `stage2/parser.mud`、`stage2/modules.mud` 适配 token 字段（ival/fval/sval）；
- `tests/bootstrap_new.py` 固定点 PASS（2547461 bytes）；stage2/bin/nblc1 跑
  tests/run：140 passed。

## v4.0 批次：修复 bootstrap_new 产物目录

- `tests/bootstrap_new.py` 产物改放 `stage2/bin/`（使 `compiler_root()`
  正确解析 stage2 与仓库根），`.gitignore` 忽略 `stage2/bin/`；
- 用 `stage2/bin/nblc1` 跑 `tests/run.py`：140 passed。

## v4.0 批次：stage2 nblc 入口新语法迁移

- `stage2/nblc.mud` 迁移到 v4 标注语法：选项记录改用具体 record 类型、
  CLI 可空字段改为空串哨兵、helper/run/main 显式 `<T>` 标注；
- `tests/bootstrap_new.py` 固定点 PASS（2546325 bytes），stage2 编译器可
  通过原有 stage1b 回归（tests/run 140 passed）。

## v4.0 批次：stage2 首批新语法迁移

- `stage2/util.mud`、`stage2/diag.mud` 改为 v4 标注语法：绑定/参数/返回值
  `<T>` 显式类型，模块级状态 `var __debug<int>` 等；
- `tests/bootstrap_new.py` 固定点 PASS（2545378 bytes）。

## v4.0 新语法主线 stage2 + 自举回归

- 新建 `stage2/`：复制 `stage1b` 当前编译器源码与自带 `std/`，作为 v4 新语法
  编译器迁移树（冻结 `stage1b` 只做 bootstrap 锚点）；
- 新增 `tests/bootstrap_new.py`：用 `stage1b` 编译 `stage2/nblc.mud` 生成
  self1.c，构建 nblc1 后再编译 stage2 生成 self2.c，校验固定点
  self1.c == self2.c；
- 首次运行 PASS fixpoint（2545066 bytes）。

## v4.0 GC array 回归扩展 2

- `gc_array_ops` 增加 array.unique 校验；v4 176 项通过。

## v4.0 批次：array.unique

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_unique`；
  `std/core/array.mud` 暴露 c_bind；typechecker 与 sorted/reversed 同组；
- 扩展 `array_sorted` 用例；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 176 项通过。

## v4.0 批次：vec.unique

- `std/core/vec.mud` 末尾新增 `unique(v)`：按首次出现顺序去重返回新向量；
  typecheck 与 clone 同组；新增 `vec_unique` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 176 项通过。

## v4.0 vec.product 空向量回归

- `vec_product` 扩展覆盖空向量 product=1 / sum=0；v4 175 项通过。

## v4.0 批次：vec.product

- `std/core/vec.mud` 末尾新增 `product(v)`；typecheck 与 sum 同组；新增
  `vec_product` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 175 项通过。

## v4.0 批次：array.product

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_product`（空数组 1，否则
  nb_mul 累乘）；`std/core/array.mud` 暴露 c_bind；typechecker 与 sum 同组；
- 扩展 `array_sorted` 用例；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 174 项通过。

## v4.0 批次：fs.rename_file

- `runtime/nbrt.h` / `nbrt_io.c` 新增 `nb_file_rename`；`std/core/fs.mud`
  暴露 `rename_file(src,dst)`；typechecker 增加静态签名；
- `fs_append_file` 用例扩展覆盖；golden modules/shapes 快照更新；genesis
  seed 重建（SAME:0）；v4 174 项通过。

## v4.0 GC 容器回归扩展

- `gc_new_apis` 增加 vec.clone / vec.concat / map.clone 校验；v4 174 项通过。

## v4.0 批次：vec.find_opt / find_last_opt

- `std/core/vec.mud` 末尾新增 `find_opt(v,x)` / `find_last_opt(v,x)`；
  typecheck 检查元素并返回 Option<T>；新增 `vec_find_opt` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 174 项通过。

## v4.0 GC array 回归扩展

- `gc_array_ops` 增加 array.concat/sorted/reversed 校验；v4 173 项通过。

## v4.0 批次：array.reversed

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_reversed`（复制后反转）；
  `std/core/array.mud` 暴露 c_bind；typechecker 与 sorted 同组；
- `array_sorted` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 173 项通过。

## v4.0 批次：array.sorted

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_sorted`（复制后排序）；
  `std/core/array.mud` 暴露 c_bind；typechecker 增加静态签名；新增
  `array_sorted` 用例；
- basic/control IR 与 golden modules/shapes 快照更新；genesis seed 重建
  （SAME:0）；v4 173 项通过。

## v4.0 批次：fs.write_lines

- `std/core/fs.mud` 末尾新增 `write_lines(path,lines)`（以 \n 连接写文件）；
  `typecheck.__fs_call` 增加静态签名；扩展 `fs_append_file` 用例；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 172 项通过。

## v4.0 批次：fs.read_lines

- `std/core/fs.mud` 末尾新增 `read_lines(path)`（read_file + string.lines）；
  `typecheck.__fs_call` 增加静态签名；扩展 `fs_append_file` 用例验证；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 172 项通过。

## v4.0 批次：vec.concat

- `std/core/vec.mud` 末尾新增 `concat(v,other)`：复制 v 后追加 other 元素；
  typecheck 检查两个 vector 并统一元素类型；新增 `vec_concat` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 172 项通过。

## v4.0 批次：array.concat

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_concat`；
  `std/core/array.mud` 暴露 c_bind；typechecker 增加元素统一检查与签名；
- `array_get_or` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 171 项通过。

## v4.0 边界 panic 回归批次 2

- 新增 `panic_array_min_empty` / `panic_vec_min_empty` /
  `panic_vec_slice_range`；v4 171 项通过。

## v4.0 批次：vec.clone

- `std/core/vec.mud` 末尾新增 `clone(v)`：复制元素到新向量；typecheck 返回
  同 vec 类型；新增 `vec_clone` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 168 项通过。

## v4.0 批次：map.clone

- `std/core/map.mud` 末尾新增 `clone(m)`：复制键值到新 map；typecheck 返回
  同 map 类型；新增 `map_clone` 用例；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 167 项通过。

## v4.0 批次：string.byte_at / char_at

- `std/core/string.mud` 末尾新增 `byte_at(s,i)` 与 `char_at(s,i)`；
  typecheck 增加静态检查；新增 `string_char_at` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 166 项通过。

## v4.0 批次：type.is_num / is_handle

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_is_num`、`nb_is_handle`；
  `std/core/type.mud` 暴露 c_bind；typechecker 增加静态签名；
- `type_predicates` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 165 项通过。

## v4.0 批次：type 标签谓词

- `runtime/nbrt.h` / `nbrt_data.c` 新增 is_int/is_float/is_str/is_arr/is_rec/
  is_null/is_function；`std/core/type.mud` 暴露 c_bind；typechecker 增加静态
  签名；
- 新增 `type_predicates` 用例；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 165 项通过。

## v4.0 批次：string.is_lower / is_upper

- `std/core/string.mud` 末尾新增 `is_lower(s)` / `is_upper(s)`；typecheck
  增加静态签名；扩展 `string_char_classes` 覆盖大小写谓词；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 164 项通过。

## v4.0 批次：string.is_ascii

- `std/core/string.mud` 末尾新增 `is_ascii(s)`（非空且全部字节 ≤ 0x7F）；
  typecheck 增加静态签名；扩展 `string_char_classes` 覆盖 ASCII/非 ASCII；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 164 项通过。

## v4.0 批次：array.find_last_opt

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_find_last_opt`；
  `std/core/array.mud` 暴露 c_bind；typechecker 与 find_opt 同组并增加签名；
- `array_get_or` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 164 项通过。

## v4.0 批次：array.find_opt

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_find_opt`（arr 按元素 /
  str 按字节匹配返回 Option）；`std/core/array.mud` 暴露 c_bind；typechecker
  增加静态签名与元素检查；
- `array_get_or` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 164 项通过。

## v4.0 批次：string.is_alnum

- `std/core/string.mud` 末尾新增 `is_alnum(s)`：非空且全部字节为数字或
  ASCII 字母返回 1；typecheck 增加静态签名；扩展 `string_char_classes`；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 164 项通过。

## v4.0 批次：string 字符类谓词

- `std/core/string.mud` 末尾新增 `is_digit` / `is_alpha` / `is_whitespace`
  （非空且全部字节满足字符类返回 1）；typecheck 增加静态签名；
- 新增 `string_char_classes` 用例；basic/control IR 与 genesis seed 重建
  （SAME:0）；v4 164 项通过。

## v4.0 fs 失败路径回归

- `fs_append_file` 用例扩展覆盖 `read_file_opt` 缺失 none、`file_size`
  缺失 -1、`remove_file` 再删返回 0；v4 163 项通过。

## v4.0 GC map 操作回归

- 新增 `gc_map_ops`：小限额 GC 下循环执行 map.put/put_if_absent/extend/get
  并校验结果；v4 163 项通过。

## v4.0 GC array 操作回归

- 新增 `gc_array_ops`：小限额 GC 下循环执行 array.sort/reverse/swap/copy/
  fill/min/max/sum 并校验结果；v4 162 项通过。

## v4.0 批次：array.sum

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_sum`（空数组 0，否则
  nb_add 累加）；`std/core/array.mud` 暴露 c_bind；typechecker 增加静态签名；
- `array_get_or` 用例扩展覆盖 sum=15；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 161 项通过。

## v4.0 边界 panic 回归批次

- 新增 `panic_vec_first_empty` / `panic_array_first_empty` /
  `panic_string_split_at_range` / `panic_vec_resize_neg`；v4 161 项通过。

## v4.0 批次：vec.sum

- `std/core/vec.mud` 末尾新增 `sum(v)`：空向量返回 0，否则以首元素起累加，
  支持 int/float；typecheck 返回元素类型；新增 `vec_sum` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 157 项通过。

## v4.0 批次：vec.slice

- `std/core/vec.mud` 末尾新增 `slice(v,from,to)`：半开区间新向量，越界或
  to<from panic；typecheck 增加整数检查与返回类型；新增 `vec_slice` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 156 项通过。

## v4.0 批次：array.min / array.max

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_min` / `nb_array_max`
  （arr，空时 panic）；`std/core/array.mud` 暴露 c_bind；typechecker 增加
  静态签名；
- `array_get_or` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 155 项通过。

## v4.0 批次：fs.file_size

- `runtime/nbrt.h` / `nbrt_io.c` 新增 `nb_file_size`；`std/core/fs.mud`
  暴露 `file_size(path)`（失败 -1）；typechecker 增加静态签名；
- `fs_append_file` 用例扩展验证大小 2；golden modules/shapes 快照更新；
  genesis seed 重建（SAME:0）；v4 155 项通过。

## v4.0 批次：fs.remove_file

- `runtime/nbrt.h` / `nbrt_io.c` 新增 `nb_file_remove`；`std/core/fs.mud`
  暴露 `remove_file(path)`（成功 1/失败 0）；typechecker 增加静态签名；
- `fs_append_file` 用例扩展验证删除后 file_exists 为 0；golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 155 项通过。

## v4.0 批次：fs.copy_file

- `std/core/fs.mud` 末尾新增 `copy_file(src,dst)`；`typecheck.__fs_call` 增加
  静态参数检查；扩展 `fs_append_file` 用例；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 155 项通过。

## v4.0 批次：vec.min / vec.max

- `std/core/vec.mud` 末尾新增 `min(v)` / `max(v)`：空向量 panic，否则按
  `<`/`>` 返回极值；typecheck 返回元素类型；新增 `vec_minmax` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 155 项通过。

## v4.0 批次：vec.first / vec.last

- `std/core/vec.mud` 末尾新增 `first(v)` / `last(v)`：空向量 panic，否则返回
  首/尾元素；typecheck 返回元素类型；新增 `vec_ends` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 154 项通过。

## v4.0 批次：array.first / array.last

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_first` / `nb_array_last`
  （arr/str，空时 panic）；`std/core/array.mud` c_bind 暴露；typechecker 增加
  静态签名；
- `array_get_or` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 153 项通过。

## v4.0 批次：map.put_if_absent

- `std/core/map.mud` 末尾新增 `put_if_absent(m,k,v)`：不存在写入返回 1，
  已存在不覆盖返回 0；typecheck 增加 key/value 检查；新增
  `map_put_if_absent` 用例；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 153 项通过。

## v4.0 批次：array.sort

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_sort`（原地升序插入排序，
  基于 `nb_le`）；`std/core/array.mud` c_bind 暴露 `sort`；typechecker 增加
  静态签名；
- `array_get_or` 用例扩展覆盖 `[3,1,2]` 升序；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 152 项通过。

## v4.0 批次：array.count / array.copy

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_count`、`nb_array_copy`；
  `std/core/array.mud` 暴露 c_bind；typechecker 增加静态签名；
- `array_get_or` 用例扩展覆盖 count/copy；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 152 项通过。

## v4.0 批次：array 查找原语

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_index_of` /
  `nb_array_last_index_of` / `nb_array_contains`；`std/core/array.mud` 暴露
  对应 c_bind；typechecker 增加静态签名与元素检查；
- `array_get_or` 用例扩展覆盖；basic/control IR 与 golden modules/shapes
  快照更新；genesis seed 重建（SAME:0）；v4 152 项通过。

## v4.0 GC 新 API 组合回归

- 新增 `gc_new_apis`：小限额 GC 下组合执行 vec.sorted/resize/fill、
  map.extend、string.reverse/trim_chars/split_at；v4 152 项通过。

## v4.0 批次：string.split_at

- `std/core/string.mud` 末尾新增 `split_at(s,i)`：返回 `[前半, 后半]`，
  i 越界 panic；typecheck 增加静态签名；新增 `string_split_at` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 151 项通过。

## v4.0 批次：string.reverse

- `std/core/string.mud` 末尾新增 `reverse(s)`（按字节反转，空串返回空串）；
  typecheck 增加静态签名；新增 `string_reverse` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 150 项通过。

## v4.0 批次：vec.sorted

- `std/core/vec.mud` 末尾新增 `sorted(v)`：复制后升序排序并返回新向量；
  typecheck 返回同 vec 类型；新增 `vec_sorted` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 149 项通过。

## v4.0 批次：vec.resize

- `std/core/vec.mud` 末尾新增 `resize(v,n,x)`（缩小截断/扩大补 x，n<0
  panic）；typecheck 增加 size 与元素检查；新增 `vec_resize` 用例；
- basic/control IR 与 genesis seed 重建（SAME:0）；v4 148 项通过。

## v4.0 批次：fs.append_file

- `std/core/fs.mud` 末尾新增 `append_file(path,s)`（O_WRONLY|O_CREAT|O_APPEND）；
  `typecheck.__fs_call` 增加静态签名；新增 `fs_append_file` 用例；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 147 项通过。

## v4.0 批次：map.extend

- `std/core/map.mud` 末尾新增 `extend(m,other)`：按 other 键序合并/覆盖；
  typecheck 增加对应调用检查；新增 `map_extend` 用例；
- 既有 golden/IR 快照无漂移；genesis seed 重建（SAME:0）；v4 146 项通过。

## v4.0 批次：string.trim_chars 系列

- `std/core/string.mud` 末尾新增 `trim_chars(s,chars)`、
  `trim_start_chars`、`trim_end_chars`；修为 `remove_prefix`/`remove_suffix`
  的静态返回类型为 `str`；typechecker 增加对应签名；
- 新增 `string_trim_chars` 用例；basic/control IR 与 genesis seed 重建
  （SAME:0）；v4 145 项通过。

## v4.0 批次：array.swap / array.fill

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_swap`（越界 panic）与
  `nb_array_fill`；`std/core/array.mud` c_bind 暴露 `swap` / `fill`；
  typechecker 增加静态签名与元素类型检查；
- `array_get_or` 用例扩展覆盖 swap/fill；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 144 项通过。

## v4.0 批次：array.reverse

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_reverse`（原地反转 arr）；
  `std/core/array.mud` c_bind 暴露 `reverse`；typechecker 增加静态签名；
- `array_get_or` 用例扩展覆盖 reverse；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 144 项通过。

## v4.0 GC vec 操作回归

- 新增 `gc_vec_ops`：小限额 GC 下执行 push/sort/reverse/insert_at/remove_at/
  swap，校验被删元素/长度/交换结果；NB_GC=stress 下输出一致；v4 144 项通过。

## v4.0 批次：vec.fill

- `std/core/vec.mud` 末尾新增 `fill(v,x)`（元素全部置 x，size 不变），导出
  加入；typechecker 增加元素类型检查；
- 新增 `vec_fill` 用例；basic/control IR 与 genesis seed 重建（SAME:0）；
  v4 143 项通过。

## v4.0 批次：array.is_empty

- `runtime/nbrt.h` / `nbrt_data.c` 新增 `nb_array_is_empty`（arr/str）；
  `std/core/array.mud` c_bind 暴露 `is_empty`；typechecker 增加静态签名；
- `array_get_or` 用例扩展覆盖空/非空 arr/str；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；v4 142 项通过。

## v4.0 vec/splitn 边界 panic 测试批次

- 新增 `panic_vec_insert_range` / `panic_vec_remove_range` /
  `panic_splitn_max` / `panic_splitn_empty` 四个退出码 2 的 panic 回归；
  v4 142 项通过。

## v4.0 批次：vec.sort

- `std/core/vec.mud` 末尾新增 `sort(v)`：原地升序插入排序，导出加入；
  typechecker 与 clear/reverse 同组做 receiver 检查；
- 新增 `vec_sort` 用例；basic/control IR 与 genesis seed 重建（SAME:0）；
  v4 138 项通过。

## v4.0 批次：string.bytes + string.is_empty

- `std/core/string.mud` 末尾新增 `bytes(s)->arr<int>` 与 `is_empty(s)->int`，
  导出加入；typechecker 增加静态签名；
- `string_replace_chars` 用例扩展覆盖 bytes/is_empty；basic/control IR 与
  genesis seed 重建（SAME:0）；v4 137 项通过。

## v4.0 批次：vec.insert_at

- `std/core/vec.mud` 末尾新增 `insert_at(v,i,x)`（i in [0,size]，越界 panic，
  右移后插入），导出加入；typechecker 增加索引/元素类型检查；
- 新增 `vec_insert_at` 用例；basic/control IR 与 genesis seed 重建（SAME:0）；
  v4 137 项通过。

## v4.0 批次：vec.swap + vec.last_index_of

- `std/core/vec.mud` 末尾新增 `swap(v,i,j)`（越界 panic）与 `last_index_of(v,x)`
  （最后匹配下标或 -1），导出加入；typechecker 增加静态签名；
- 新增 `vec_swap` / `vec_last_index` 用例；basic/control IR 与 genesis seed
  重建（SAME:0）；v4 136 项通过。

## v4.0 批次：string.replace_first/chars + vec.remove_at

- `std/core/string.mud` 末尾新增 `replace_first(s,old,new)` 与 `chars(s)`
  （按字节生成单字节字符串数组），导出加入；typechecker 增加静态签名；
- `std/core/vec.mud` 末尾新增 `remove_at(v,i)`（越界 panic，返回被删元素并
  左移），导出加入；typechecker 返回元素类型；
- 新增 `string_replace_chars` / `vec_remove_at` 用例；basic/control IR 与
  genesis seed 重建（SAME:0）；v4 134 项通过。

## v4.0 批次：vec.index_of/count + string.splitn

- `std/core/vec.mud` 末尾新增 `index_of(v,x)`（首下标或 -1）与 `count(v,x)`，
  导出加入；typechecker 与 contains 同组做元素类型统一；
- `std/core/string.mud` 末尾新增 `splitn(s,sep,max)`（最多 max 段；max<=0
  或空分隔符 panic），导出加入；typechecker 增加 `(str,str,int)->arr<str>`；
- 新增 `vec_index_count` / `string_splitn` 用例；basic/control IR 与 genesis
  seed 重建（SAME:0）；v4 132 项通过；140 回归通过。

## v4.0 format 双占位符快路径

- `runtime/nbrt_value.c` `nb_format_fast`：模板恰含两个 `{}` 且无其他花括号、
  两个实参均为 str 时，用 memchr 精确定位并一次按精确长度拼接，避免通用扫描；
- 临时用例验证多模板输出一致；待批次 bench/回归确认。

## v4.0 split_whitespace 批次验证

- `string_split_ws` 定向通过；genesis seed 重建（SAME:0）。

## v4.0 string.split_whitespace

- `std/core/string.mud` 末尾新增按 ASCII 空白切分；typechecker 增加静态签名；
  新增 `string_split_ws` 用例；待批次运行与 seed 重建。

## v4.0 option.contains

- `std/core/option.mud` 末尾新增 `contains(o,v)->int`；typechecker 增加静态检查；
  新增 `option_contains` / `bad_option_contains` 用例；v4 129 项通过，genesis
  seed 重建（SAME:0）。

## v4.0 批次验证（vec.reverse/contains + nbx_alloc_mul 内联）

- 更新 basic/control IR 快照；140 回归、v4 127 项通过；
- `nbx_alloc_mul` 内联后重新 bootstrap mainline，bench min/median 21% PASS。

## v4.0 vec.reverse / vec.contains 批次验证

- 补 `vec_contains` 用例；定向验证 `vec_reverse` / `vec_contains` 通过；
  genesis seed 重建（SAME:0）；basic/control IR 快照待下次批次更新。

## v4.0 vec.reverse

- `std/core/vec.mud` 末尾新增 `reverse(v) -> null`（原地首尾交换），导出加入；
  typechecker `__vec_call` 增加 receiver 检查；新增 `vec_reverse` 用例；
  待批次运行与 seed 重建。

## v4.0 map.values

- `std/core/map.mud` 末尾新增 `values(m) -> arr<V>`（按插入序返回 vals 切片），
  导出加入；typechecker `__map_call` 增加 `values` 静态返回类型；
- `map_get_or` 用例扩展覆盖 values；v4 map_get_or 通过，genesis seed 重建（SAME:0）。
## v4.0 option.to_array

- `std/core/option.mud` 末尾新增 `to_array(o) -> arr<T>`（none -> []，some -> [x]），
  导出加入；typechecker `__option_call` 增加静态检查；
- 新增 `option_to_array` 用例，v4 125 项通过；genesis seed 重建（SAME:0）；
  140 回归与 bench 护栏通过。

## v4.0 array.first_opt / last_opt

- `runtime/nbrt_data.c` / `nbrt.h` 新增 `nb_array_first_opt` / `nb_array_last_opt`
  （arr/str 空给 none，否则 some(首/尾元素)，复用静态 Option shape）；
- `std/core/array.mud` 以 c_bind 暴露 first_opt/last_opt（保持 strict_std 通过）；
- typechecker `__array_call` / `__bind_func_type` 增加静态签名；
- `array_get_or` 用例扩展覆盖 arr/空数组/str；v4 124 项通过；basic/control IR
  与 golden modules/shapes 更新；genesis seed 重建（SAME:0）；140 回归与 bench
  护栏通过。

## v4.0 option.map_or_else

- `std/core/option.mud` 末尾新增 `map_or_else(o, default_fn, f)`（none 调
  零参 default_fn，some 调 f），导出加入；
- typechecker `__option_call` 增加静态检查（两个回调元数与参数/返回类型统一）；
- 新增 `option_map_or_else` / `bad_option_map_or_else`，v4 124 项通过；
  genesis seed 重建（SAME:0）；140 回归与 bench 护栏通过。

## v4.0 option.xor

- `std/core/option.mud` 末尾新增 `xor(a,b)`（恰有一个 some 时返回该 some，
  否则 none），导出加入；
- typechecker `__option_call` 增加静态检查（两侧均为 Option 且元素类型统一）；
- 新增 `option_xor` / `bad_option_xor`，v4 122 项通过；genesis seed 重建
  （SAME:0）；140 回归与 bench 护栏通过。

## v4.0 format 快路径边界回归

- 新增 `format_edges`：无括号模板、单占位符带前后缀、"{}"、转义 "{{}}"、
  双占位符模板；v4 120 项通过。
## v4.0 map 扩容 GC 回归

- 新增 `gc_map_grow`：小限额 GC 下写入 100 个字符串键并查询，覆盖 map 扩容/
  slots 重建期间的 GC 引用；NB_GC=stress 手动验证通过；v4 119 项通过。
## v4.0 vec 跨块增长 GC 回归

- 新增 `gc_vec_grow`：小限额 GC 下 push 200 元素并累加读回，覆盖 vec 跨块增长
  时 nb_vec_push 临时块/数组引用；NB_GC=stress 下手动验证通过；v4 118 项通过。
## v4.0 option.zip

- `std/core/option.mud` 末尾新增 `zip(a, b, f) -> Option<U>`（任一 none 给
  none，否则 some(f(a.value, b.value))），导出加入；
- typechecker `__option_call` 增加静态检查（函数 2 参、参数分别与两侧元素
  统一，返回 Option<f 返回类型>）；
- 新增 `option_zip` / `bad_option_zip`，v4 117 项通过；genesis seed 重建
  （SAME:0）；140 回归与 bench 护栏通过。

## v4.0 format 单占位符通用快路径

- `runtime/nbrt_value.c` `nb_format_fast`：模板仅含一个 `{}`（任意前后缀）时
  用 memchr 定位并一次按精确长度拼接 prefix+arg+suffix，避免通用扫描/上界分配；
- 不改变生成 C / nbrt.h / seed；140 + v4 115 回归通过；perf 4 项与 bench 护栏
  （min/median 21%）通过。

## v4.0 rfind 越界 panic 回归

- 新增 `panic_rfind_range`：string.rfind from > len 时 panic 退出码 2 且消息含
  `rfind: from out of range`；v4 115 项通过。
## v4.0 c_bind 全家族静态签名回归扩展

- `cbind_static` 追加 c_bind_field_set / c_bind_deref / c_bind_deref_set 的
  静态类型调用校验；v4 114 项通过。
## v4.0 option.map_or

- `std/core/option.mud` 末尾新增 `map_or(o, default, fn(T)->U) -> U`，导出加入；
- typechecker `__option_call` 增加静态检查（回调 1 参、参数与 T 统一、返回值与
  default 统一为 U）；
- 新增 `option_map_or` / `bad_option_map_or`，v4 114 项通过；genesis seed 重建
  （SAME:0）；140 回归与 bench 护栏通过。

## v4.0 parse_int_opt 边界回归

- `string_ops` 增加 INT64_MIN / INT64_MAX 解析与尾随非数字 none 校验；
  v4 112 项通过。
## v4.0 NB_GC 小限额环境变量回归

- 新增 `gc_limit_env`：编译含 map/string 创建循环的程序，以 NB_GC=64 运行，
  验证自动按限额触发收集；v4 112 项通过。
## v4.0 vec.clear 后 push 复用回归

- `vec_get_or` 用例追加 clear 后 push(7) 并 get 校验 size/块复用；v4 111 项通过。
## v4.0 split_once 空分隔符 panic 回归

- 新增 `panic_split_once_empty`：string.split_once("abc","") 退出码 2 且消息含
  `empty separator`；v4 111 项通过。
## v4.0 arena 分配内联快路径

- `runtime/nbrt_internal.h`：`nbx_arena_alloc_kind` 改为 static inline，GC 关闭
  时直接调用 `nbx_arena_bump`；
- `runtime/nbrt_core.c`：拆出 `nbx_arena_bump`（纯 bump），`nbx_arena_alloc`
  保留 GC 检查包装，`nbx_alloc_mul` 走 inline kind（去掉重复 nbx_gc_on 检查）；
- 不改变 nbrt.h / 生成 C / seed；140 + v4 110 回归通过；mainline bootstrap
  后 bench min 19% / median 21% PASS。

## v4.0 array.get_or 默认值类型回归

- 新增 `bad_array_get_or`：array.get_or(a,0,"s") 与 arr<int> 元素类型冲突
  应报 type mismatch；v4 110 项通过。
## v4.0 string.remove_prefix / remove_suffix

- `std/core/string.mud` 末尾新增 `remove_prefix(s,pre)` / `remove_suffix(s,suf)`
  （不匹配原样返回），导出加入；typechecker 沿用 starts_with 组静态签名；
- `string_ops` 覆盖命中移除，`bad_string_prefix` 覆盖参数错误；basic/control
  IR 与 genesis seed 重建（SAME:0）；140 + v4 109 回归与 bench 护栏通过。

## v4.0 map.clear 复用回归

- 新增 `map_clear_reuse`：写入 12 键 -> clear -> 再写 12 键，覆盖哈希 slots
  在重建后的查找；同时手动验证 NB_GC=stress 下输出一致；v4 109 项通过。
## v4.0 array.get_or

- `runtime/nbrt_data.c` / `nbrt.h` 新增 `nb_array_get_or(a,i,d)`（arr/str 越界
  返回默认值，str 给字节码位）；`std/core/array.mud` 以 c_bind 暴露 `get_or`
  （不引入未标注 lambda，保持 strict_std_array_record 通过）；
- typechecker `__array_call` 与 `__bind_func_type` 增加静态签名；
- 新增 `array_get_or` 运行用例，v4 108 项通过；basic/control IR 与 golden
  modules/shapes 快照更新；genesis seed 重建（SAME:0）；140 回归与 bench
  护栏通过。

## v4.0 vec.extend 及已缺的 vec 静态特判

- `std/core/vec.mud` 末尾新增 `extend(v, arr)`（逐个 push），导出加入；
- typechecker `__vec_call` 补齐 `first_opt/last_opt/is_empty/clear/extend`
  静态特判（此前部分调用依赖未标注导出类型推断；extend 在严格标注模块会
  报 mismatch）；
- `vec_get_or` / `bad_vec_get_or` 覆盖 extend 正常与数组参数类型错误；
  140 + v4 107 回归、genesis seed（SAME:0）与 bench 护栏通过。

## v4.0 string.split_once

- `std/core/string.mud` 末尾新增 `split_once(s, sep) -> Option<arr<str>>`
  （空分隔符 panic；未命中 none；命中 [前, 后]），导出加入；
- typechecker `__string_call` 增加静态签名；`string_ops` 覆盖命中/未命中，
  `bad_string_prefix` 覆盖参数错误；basic/control IR 与 genesis seed 重建
  （SAME:0）；140 + v4 107 回归与 bench 护栏通过。

## v4.0 pad 非法 fill panic 回归

- 新增 `panic_pad_fill`：pad_left 填充串长度不是 1 时 panic 退出码 2 且消息含
  `fill must be one byte`；v4 107 项通过。
## v4.0 map.is_empty / clear

- `std/core/map.mud` 末尾新增 `is_empty(m)` / `clear(m)`（size 归零，后续
  put 达阈值时重建 slots），导出加入；
- typechecker `__map_call` 增加静态签名；
- `map_get_or` 用例扩展覆盖非空/clear 后为空；genesis seed 重建（SAME:0）；
  140 + v4 106 回归与 bench 护栏通过。

## v4.0 vec.is_empty / clear

- `std/core/vec.mud` 末尾新增 `is_empty(v) -> int` 与 `clear(v) -> null`
  （size 归零），导出加入；
- typechecker `__vec_call` 增加 receiver 检查与静态签名；
- `vec_get_or` 用例扩展覆盖非空/clear 后为空；basic/control IR 与 genesis
  seed 重建（SAME:0）；140 + v4 106 回归与 bench 护栏通过。

## v4.0 string.trim_start / trim_end

- `std/core/string.mud` 末尾新增 `trim_start(s)` / `trim_end(s)`，导出加入；
- typechecker `__string_call` trim 组补充静态签名；
- `string_ops` 覆盖前后空白裁剪，`bad_string_prefix` 覆盖参数错误；
  basic/control IR 与 genesis seed 重建（SAME:0）；140 + v4 106 回归与 bench
  护栏通过。

## v4.0 string.count

- `std/core/string.mud` 末尾新增 `count(s, sub)`（非重叠计数；空子串返回
  len(s)+1），导出加入；typechecker `__string_call` 增加 `(str,str)->int`
  静态签名；`string_ops` 覆盖重叠/空串，`bad_string_prefix` 覆盖参数错误；
  basic/control IR 与 genesis seed 重建（SAME:0）；140 + v4 106 回归与 bench
  护栏通过。

## v4.0 string.to_upper / to_lower

- `std/core/string.mud` 末尾新增 ASCII `to_upper(s)` / `to_lower(s)`，导出加入；
- typechecker `__string_call` 增加 `(str)->str` 静态签名；
- `string_ops` 覆盖大小写转换并保留非字母，`bad_string_prefix` 覆盖参数错误；
  basic/control IR 与 genesis seed 重建（SAME:0）；140 + v4 106 回归与 bench
  护栏通过。

## v4.0 vec.first_opt / last_opt

- `std/core/vec.mud` 末尾新增 `first_opt(v)` / `last_opt(v) -> Option<T>`
  （空向量给 none），导出加入；
- typechecker `__vec_call` 增加静态 Option 元素类型推导；
- `vec_get_or` 用例扩展覆盖 first/last/空向量；basic/control IR 与 genesis
  seed 重建（SAME:0）；140 + v4 106 回归与 bench 护栏通过。

## v4.0 string.lines

- `std/core/string.mud` 末尾新增 `lines(s) -> arr<str>`（按 '\n' 切分、去掉每段
  末尾 '\r'、末尾换行不产生额外空段、空串给空数组），导出加入；
- typechecker `__string_call` 增加 `(str)->arr<str>` 静态签名；
- `string_ops` 覆盖 CRLF/尾换行/空串，`bad_string_prefix` 覆盖参数错误；
  basic/control IR 与 genesis seed 重建（SAME:0）；140 + v4 106 回归与 bench
  护栏通过。

## v4.0 string.pad_left / pad_right

- `std/core/string.mud` 末尾新增 `pad_left(s,width,fill)` /
  `pad_right(s,width,fill)`（fill 必须是单字节，宽度不足时补到 width），导出
  加入；
- typechecker `__string_call` 增加 `(str,int,str)->str` 静态签名；
- `string_ops` 覆盖左右补齐，`bad_string_prefix` 覆盖参数类型错误；
  basic/control IR 与 genesis seed 重建（SAME:0）；140 + v4 106 回归与 bench
  护栏通过。

## v4.0 GC stress 容器扩展

- `gc_stress` 用例扩展为在 NB_GC=stress 下同时创建 string/map/vec/Option
  并读写，覆盖每次分配触发收集时容器与 Option 遍历；v4 106 项通过。
## v4.0 vec.get_or

- `std/core/vec.mud` 末尾新增 `get_or(v,i,d)`（越界返回默认值），导出加入；
- typechecker `__vec_call` 增加索引类型与默认元素类型静态检查；
- 新增 `vec_get_or` / `bad_vec_get_or`，v4 106 项通过；basic/control IR 与
  genesis seed 重建（SAME:0）；140 回归与 bench 护栏通过。

## v4.0 map.get_or

- `std/core/map.mud` 末尾新增 `get_or(m,k,d)`（不存在返回默认值），导出加入；
- typechecker `__map_call` 增加键类型与默认值类型静态检查；
- 新增 `map_get_or` / `bad_map_get_or`，v4 104 项通过；genesis seed 重建
  （SAME:0）；140 回归与 bench 护栏通过。

## v4.0 GC 容器混合回归

- 新增 `gc_containers`：小限额 GC 下循环创建 map/vec/string/Option，覆盖
  record/array/str/shape 与 Option 嵌套遍历；v4 102 项通过。
## v4.0 option.unwrap_or_else

- `std/core/option.mud` 末尾新增 `unwrap_or_else(o, fn() -> T)`（none 时调用
  零参回调），导出加入；
- typechecker `__option_call` 增加静态检查（回调元数 0、返回值与元素类型统一）；
  `option_flatten_or` 用例覆盖 none/some 分支；genesis seed 重建（SAME:0）；
  140 + v4 101 回归与 bench 护栏通过。

## v4.0 fs.read_file_opt

- `std/core/fs.mud` 末尾新增 `read_file_opt(path) -> Option<str>`（file_exists
  为 0 给 none，否则 read_file 包装），导出加入；typechecker `__fs_call`
  增加静态签名；`io_ops` / `bad_io_arg` 覆盖；genesis seed 重建（SAME:0）；
  140 + v4 101 回归与 bench 护栏通过。

## v4.0 string.parse_int_opt / parse_float_opt

- `runtime/nbrt_value.c` / `nbrt.h`：新增 `nb_parse_int_opt`（与 parse_int
  同规则含 INT64_MIN / 溢出，非法给 none）与 `nb_parse_float_opt`（复用
  parse_float 校验，非法给 none）；使用静态 Option has/value shape；
- `std/core/string.mud` 末尾绑定并导出 `parse_int_opt` / `parse_float_opt`；
- typechecker `__bind_func_type` 与 `__string_call` 增加静态 Option 签名；
- `string_ops` 覆盖合法/越界 none，`bad_string_prefix` 覆盖参数类型错误；
  basic/control IR 与 golden modules/shapes 快照更新；genesis seed 重建
  （SAME:0）；140 + v4 101 通过；bench min/median 19% PASS。

## v4.0 io.read_line_opt

- `std/core/io.mud` 末尾新增 `read_line_opt(fd) -> Option<str>`（read_line 的
  Option 包装，导出加入，保持既有行号）；
- typechecker `__io_call` 增加 `read_line_opt(int)->Option<str>` 静态签名；
- `io_ops` 增加 read_line_opt/read_byte_opt 类型检查，`bad_io_arg` 覆盖
  read_line_opt 参数类型错误；basic/control IR 快照与 genesis seed 重建
  （SAME:0）；v4 101 / 140 回归与 bench 护栏通过。

## v4.0 repeat 负计数 panic 回归

- 新增 `panic_repeat_neg`：string.repeat("a", -1) 退出码 2 且 stderr 含
  `repeat: negative count`；v4 101 项通过。
## v4.0 nb_vec_push shape 字段索引缓存

- `runtime/nbrt_data.c`：`nb_vec_push` 按最新 shape 缓存 blocks/size 字段下标，
  热路径直接读写 `r->vals[ib/is]`，避免每次 push 都做 `nb_field_c` 的键比较；
  不同 shape 切换时重新查名。
- 140 + v4 100 回归通过；bootstrap/bench 护栏通过。

## v4.0 vec.push runtime 快路径

- `runtime/nbrt_data.c` / `runtime/nbrt.h`：新增 `nb_vec_push(v,x)`，直接读写
  record[blocks,size]（nb_field_c 缓存 + 32 分块位运算 + 必要时批量补块），
  避免语言层多次字段查找与通用除法取模；
- `std/core/vec.mud`：push 委托 `__push = c_bind_func("nb_vec_push", ...)`，
  保持原文件行号不变（冻结 panic 行号不受影响）；
- `typecheck.__bind_func_type` 增加 nb_vec_push 静态签名；
- 更新 basic/control IR 与 golden modules/shapes 快照；genesis seed 重建
  （SAME:0）；v4 100 + 140 回归通过；
- bench min 18% / median 20% PASS（min 0.209s，较此前约 0.24s 下降）。

## v4.0 nb_format_fast 单扫描

- `runtime/nbrt_value.c`：`nb_format_fast` 改为先按上界（模板长度 + 各 str
  实参长度）一次分配，再单扫描校验并写出，消除原先的模板预扫描/总长计算；
- `tests/perf.py` 中 format("{}: {}",[1,2]) x 100k 由 0.027s 降至 0.023s；
- 140 + v4 100 回归通过；bootstrap perf 0.228s；bench 护栏通过。

## v4.0 format 快路径

- `runtime/nbrt_value.c` `nb_format_fast`：
  - 无花括号模板且 argc=0 时直接返回原模板串（不分配）；
  - 模板恰为 "{}" 且单实参 str 时直接返回该实参串（不分配）；
- 140 + v4 100 回归通过；mainline bootstrap + bench 护栏通过。

## v4.0 运行时拷贝路径 memcpy 化

- `runtime/nbrt_value.c`：`nbx_str_copy` / `nbx_cstr_copy` 用 memcpy；
  `nbx_cstr_arg` 用 memchr 检 NUL；
- `runtime/nbrt_data.c`：`nb_rec_new_shape` 复用 `nbx_fill_vals`；动态记录
  shape 名字/长度/值初始化用 memset/批量填充；`nb_rec_key`、`nb_keys`、
  `nb_slice(arr)` 用 memcpy；
- 140 + v4 100 回归通过；mainline bootstrap 后 bench min 20% / median 19% PASS。

## v4.0 运行时数组构造快路径

- `runtime/nbrt_data.c`：新增 `nbx_fill_vals`（n>=16 用 memcpy 倍增填充）；
  `nb_filled`/`nb_arr_new`/`nb_arr_grow` 改用批量填充/拷贝；
  `nb_vec_to_arr` 改为按 32 元素块 memcpy（减少逐元素 div/mod 与边界检查）；
- `tools/prof.py`：补链 `nbrt_gc.o`，修复 profiling 构建缺 GC 符号；
- 变量回归 140 + v4 100 通过；mainline bootstrap 后 bench min 20% /
  median 21% PASS。

## v4.0 普通调用快速跳过模块特判

- typechecker `__call`：仅当 callee 为 `Field(Sym, ...)` 时才依次尝试 std 模块
  特判，普通直接函数调用不再逐个调用 10 个特判函数；
- 同源对比 median 98%；genesis seed 重建（SAME:0）；v4 100 项 / 140 项回归
  与 bench 护栏通过。

## v4.0 模块调用分派顺序优化

- typechecker `__call` 的模块特判顺序改为按编译器自身高频调用排序：
  string -> array -> map -> io -> record -> vec -> option -> type -> fs -> gc，
  减少 string/array/map 调用前无效的模块查找；
- 同源对比 min 93% / median 98%；genesis seed 重建（SAME:0）；
  mainline bootstrap + bench 护栏通过。

## v4.0 strict 未解析类型归属模块修复

- typechecker strict 未解析类型报错改用 `mr.mod`（原先用循环结束时残留的
  `st.mod_name`，会把 std 模块的未解析类型错报到入口模块）；
- 新增 `strict_std_vec` 回归：断言错误归属 `std/core/vec` 且为 unresolved；
  v4 100 项通过；genesis seed 重建（SAME:0）；bench min/median 与护栏通过。

## v4.0 string.repeat

- `std/core/string.mud` 末尾新增 `repeat(s, count)`（负 count panic，用
  array.filled + __join_n 一次拼接）；导出加入；
- typechecker `__string_call` 增加 `repeat(str,int)->str` 静态签名；
- `string_ops` 覆盖 repeat("ab",3)，`bad_string_prefix` 覆盖参数类型错误；
- basic/control IR 快照与 genesis seed 重建（SAME:0）；
- mainline bootstrap 后 bench min/median 21% PASS。

## v4.0 未绑定类型变量统一

- typechecker `__unify_d`：两个都未绑定且 mask 为 0 的 var 统一时直接合并
  （`na.a = rb`）而不是记 mismatch；修复 c_bind poly 变量在 strict 模块中
  相互统一（如 nb_arr_grow/nb_set_at/nb_filled 组合）产生的误报；
- 同时消除 std/core/vec 在 --strict-std 下的 2 个内部 mismatch（模块本身通过）；
- 新增 `strict_var_unify` 回归，v4 99 项通过；genesis seed 重建（SAME:0）；
- mainline bootstrap 后 bench min 18% / median 19% PASS。

## v4.0 string.rfind / rfind_opt

- `std/core/string.mud` 末尾新增 `rfind(s, sub, from)`（from 为搜索起点上界，
  空子串返回 from）与 `rfind_opt(...) -> Option<int>`；导出加入；
- typechecker `__string_call` 增加 `rfind(str,str,int)->int` 与
  `rfind_opt(str,str,int)->Option<int>` 静态签名；
- `string_ops` 覆盖 rfind/rfind_opt 命中与 none，`bad_string_prefix` 覆盖
  rfind_opt 参数类型错误；
- basic/control IR 快照与 genesis seed 重建（SAME:0）；
- mainline bootstrap 后 bench min 21% / median 22% PASS。

## v4.0 string.contains

- `std/core/string.mud` 末尾新增 `contains(s, sub)`（find>=0 返回 1/0），导出
  加入；typechecker `__string_call` 增加 `(str,str)->int` 静态签名；
- `string_ops` 增加命中/未命中用例；basic/control IR 快照与 genesis seed
  重建（自编译 SAME:0）；
- mainline bootstrap 后 bench min 19% / median 21% PASS。

## v4.0 string.replace

- `std/core/string.mud` 末尾新增 `replace(s, old, neu)`（按 find 循环切片拼接，
  empty old 原样返回），导出加入；typechecker `__string_call` 增加
  `(str,str,str)->str` 静态签名；`string_ops` / `bad_string_prefix` 覆盖；
- basic/control IR 快照同步。

## v4.0 c_bind_* 静态签名

- typechecker `__bind_func_type` 为 std/core 使用的 runtime 原语补充静态签名：
  `nb_at_opt`（Option<elem>）、`nb_open/close/read_fd/write_fd/isatty`、
  `nb_is_str`、`nb_environment`（str?）、`nb_arguments`、
  `nb_executable_path`、`nb_exit`、`nb_file_exists`、`nb_to_float`/`nb_to_int`、
  `nb_format_ok`/`nb_format_fast`、`nb_vec_to_arr`、`nb_field`/`nb_set_field`；
  c_bind_field/deref/alloc 继续由角色表静态定类型；
- 新增 `cbind_static`（Option/field/alloc/value 静态检查）与
  `bad_cbind_static`（nb_file_exists 传 int 报错），v4 98 项通过；
- spec/12 增加 c_bind_* 静态签名说明；genesis seed 重建（SAME:0）；
- bench min 21% / median 22% PASS。

## v4.0 string.trim

- `std/core/string.mud` 末尾新增 `trim(s)`，按 `__is_space` 去除首尾空白并
  用 `slice` 返回新串；导出加入 `trim`；
- typechecker `__string_call` 增加 `trim(str) -> str` 静态签名；
- `string_ops` 增加 `trim("  hi \t") == "hi"`，`bad_string_prefix` 增加
  `trim(2)` 参数检查；
- basic/control IR 快照与 genesis seed 重建（自编译 SAME:0）；
- mainline 重新 bootstrap，bench `--reps 3 --guardrail 25`：min/median 22%
  PASS（0.243s/0.245s vs 1.113s/1.135s）。

## v4.0 string.starts_with / ends_with

- `std/core/string.mud` 末尾新增 `starts_with(s, pre)`、`ends_with(s, suf)`，
  导出一并加入；前置声明在文件末尾保持既有函数行号；
- typechecker `__string_call` 增加静态签名（str,str -> int）；
- 测试 `string_ops` 覆盖大小写/空匹配，新增 `bad_string_prefix`；
- basic/control IR 快照与 genesis seed 重建（自编译 SAME:0）；
- 重新 bootstrap mainline 后 bench `--reps 3 --guardrail 25`：min 19% /
  median 21% PASS（0.219s/0.241s vs 1.133s/1.137s）。

## v4.0 string.find_opt

- `std/core/string.mud` 追加 `find_opt(s, sub, from) -> Option<int>`（定义在文件
  末尾以保持既有函数行号，避免冻结 panic 行号变化）；
- typechecker 为 `__string_call` 增加 `find_opt` 静态签名（str,str,int ->
  Option<int>）；
- 新测试 `string_ops` 覆盖 some/none 与 `bad_string_arg`；basic/control IR
  快照与 genesis seed 同步重建（自编译 SAME:0）。

## v4.0 array.at_opt 负索引回归

- array_at_opt 用例增加负索引校验（-1 -> none）；v4 回归 94 项。
## v4.0 nb_at_opt 使用静态 Option 形状

- `runtime/nbrt_data.c`：nb_at_opt 使用静态 has/value NbShape 与
  nb_rec_new_shape，避免每次调用创建动态 shape/名字表。
- v4 array_at_opt 与 140 项回归通过。

## v4.0 GC 对象表缓冲复用

- `runtime/nbrt_gc.c`：对象地址表及其基数排序临时数组按需扩容后缓存复用，
  收集过程不再每次 malloc/free 两块临时缓冲。
- v4 gc/gc_stress/gc_handles 与 140 项回归通过。

## v4.0 GC handle 遍历回归

- 新增 gc_handles 用例：小限额 GC 下循环 malloc/free handle，验证
  HANDLE 对象及关闭句柄路径在收集下正常；v4 回归 94 项。

## v4.0 array.at_opt str 路径回归

- array_at_opt 用例补充字符串索引路径（at_opt("Z", 0) -> some(90)）；
  v4 回归 93 项。

## v4.0 map.remove_opt（Option 返回）

- `stage1b/std/core/map.mud`：新增 remove_opt（不存在 none，存在删除并
  返回 some(旧值)）。
- `stage1b/typecheck.mud`：`__map_call` 支持 remove_opt 返回 `Option<V>`。
- 新增 map_remove_opt；v4 回归 93 项。

## v4.0 array.at_opt（Option 返回）

- `runtime/nbrt_data.c` / `nbrt.h`：新增 `nb_at_opt`（arr/str 越界返回
  none 形状 record，否则 some 形状 record）。
- `stage1b/std/core/array.mud`：at_opt 绑定 nb_at_opt（c_bind 保持
  --strict-std 通过）。
- `stage1b/typecheck.mud`：`__array_call` 支持 at_opt 返回 `Option<T>`
  （arr 元素 / str 字节）。
- 新增 array_at_opt；basic/control IR 与 golden 快照更新；v4 回归 92 项。

## v4.0 vec.get_opt（Option 返回）

- `stage1b/std/core/vec.mud`：新增 get_opt（越界 none，否则 some）。
- `stage1b/typecheck.mud`：get_opt 返回 Option<T>；basic/control IR 快照更新。
- 新增 vec_get_opt；v4 回归 91 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 vec.pop_opt（Option 返回）

- `stage1b/std/core/vec.mud`：新增 pop_opt（空向量 none，否则弹出尾元素
  some）。
- `stage1b/typecheck.mud`：`__vec_call` 支持 pop_opt 返回 `Option<T>`。
- 新增 vec_pop_opt；v4 回归 90 项。

## v4.0 map.get_opt（Option 返回）

- `stage1b/std/core/map.mud`：新增 get_opt（存在返回 Option<V> some，缺失
  返回 none；保留旧 get 兼容行为）。
- `stage1b/typecheck.mud`：`__map_call` 支持 get_opt 返回 `Option<V>` 并
  检查键类型。
- 新增 map_get_opt / bad_map_get_opt；v4 回归 89 项。

## v4.0 option.or_with / option.flatten

- `stage1b/std/core/option.mud`：新增 or_with（some 保持，none 取备用
  Option；避开关键字 `or` 命名）与 flatten（展开 Option<Option<T>>）。
- `stage1b/typecheck.mud`：检查 or_with 两参 Option 元素类型统一；
  flatten 要求元素为 Option 并返回内层元素 Option。
- 新增 option_flatten_or / bad_option_flatten / bad_option_or；v4 回归 87 项。

## v4.0 option.or_else

- `stage1b/std/core/option.mud`：新增 or_else（none 调用零参回调返回
  Option，some 保持原值）。
- `stage1b/typecheck.mud`：检查回调零参且返回 Option，统一元素类型。
- 新增 option_or_else / bad_option_or_else；v4 回归 84 项。

## v4.0 option.and_then

- `stage1b/std/core/option.mud`：新增 and_then（some 调用返回 Option 的
  回调，none 保持 none）。
- `stage1b/typecheck.mud`：`and_then(Option<T>, fn(T)->Option<U>) ->
  Option<U>` 检查回调元数/参数与返回 Option。
- 新增 option_and_then / bad_option_and_then；v4 回归 82 项。

## v4.0 option.filter / option.expect

- `stage1b/std/core/option.mud`：新增 filter（谓词为真保留值）与 expect
  （none 时 panic(msg)）。
- `stage1b/typecheck.mud`：`option.filter(Option<T>, fn(T)->int) -> Option<T>`
  检查回调元数/参数/返回 int；`option.expect(Option<T>, str) -> T`。
- 新增 option_filter_expect / bad_option_filter / bad_option_expect；v4
  回归 80 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 option.map 高阶类型传播

- `stage1b/std/core/option.mud`：新增 `map(o, f)`（none 保持 none，some
  调用 f 并包装）。
- `stage1b/typecheck.mud`：`__option_call` 支持 `option.map(Option<T>,
  fn(T)->U) -> Option<U>`，严格上下文检查函数元数/参数类型，返回类型传播
  回调返回类型 U。
- 新增 option_map / bad_option_map；v4 回归 77 项；140 项回归与自编译通过；
  seed fixpoint 验证。

## v4.0 io 读函数静态签名回归覆盖

- io_ops 增加 read_fd/read_line/read_all 返回类型标注校验；v4 回归 75 项。

## v4.0 多静态库链接修复

- `runtime/nbrt.h`：加入 `NBRT_H` 头文件保护与 `NB_WEAK` 宏（include 保持
  在前三行，兼容生成 C 的 runtime 提取）。
- `stage1b/emit_c.mud`：lib 模式把 `nb_file_names` / `nb_file_count` 标记
  为 `NB_WEAK`，避免同时链接多个静态库时重复符号；lib 头文件可同时包含。
- static_lib 测试新增第二个静态库同时链接/头文件包含验证；golden
  modules/shapes 更新；v4 回归 75 项；140 项回归与自编译通过；seed fixpoint
  验证。

## v4.0 字段访问/赋值接收者严格检查

- `stage1b/typecheck.mud`：字段读取与字段赋值在严格上下文中，非 record /
  var / unknown 的接收者报 `type mismatch: field receiver (...)`。
- 新增 bad_field_receiver / bad_field_assign_receiver；v4 回归 75 项；140
  项回归与自编译通过；seed fixpoint 验证。

## v4.0 and/or 操作数严格检查

- `stage1b/typecheck.mud`：`and` / `or` 操作数改用 `__need_mask`，严格
  上下文非 int 报 type mismatch。
- 新增 logic_ops / bad_logic；v4 回归 73 项；140 项回归与自编译通过；seed
  fixpoint 验证。

## v4.0 `in` / `not in` 元素兼容检查

- `stage1b/typecheck.mud`：严格上下文下 `x in arr` / `x not in arr` 对
  具体 `arr<T>` 检查左值类型与元素类型兼容，失配报 `type mismatch: in
  element (...)`；int/float 互通。
- 新增 in_ops / bad_in_ops；v4 回归 71 项；140 项回归与自编译通过；seed
  fixpoint 验证。

## v4.0 比较运算静态类型检查

- `stage1b/typecheck.mud`：严格上下文下 `==` / `!=` / `is` / `is not`
  两侧已知类型不同时报 `type mismatch: compare (A vs B)`；允许 int/float
  互通、null 与 nullable 比较。
- 新增 compare_ops / bad_compare；v4 回归 69 项；140 项回归与自编译通过；
  seed fixpoint 验证。

## v4.0 GC 闭包/作用域遍历回归

- 新增 gc_closures 用例：小限额 GC 下反复创建捕获闭包与字符串，验证
  CLOSURE/SCOPE/STR 跨收集存活与精确遍历；v4 回归 67 项。

## v4.0 多态内建签名标记与 std array/record 严格通过

- `stage1b/typecheck.mud`：类型节点增加 `poly` 标记，`__bind_func_type`
  为 nb_len/nb_at/nb_set_at/nb_filled/nb_arr_grow/nb_slice/nb_keys/
  nb_has_field 等内建多态签名创建的类型变量标记为 poly；`--strict` 未解析
  类型统计跳过这些内建多态占位变量。
- `std/core/array` 与 `std/core/record` 在 `--strict-std` 下通过；新增
  strict_std_array_record 用例；v4 回归 66 项；140 项回归与自编译通过；
  seed fixpoint 验证。

## v4.0 嵌套 Option/vec/arr 标注回归

- 新增 nested_annot 用例：覆盖 `Option<vec<int>>`、`arr<Option<int>>`
  以及 `lmb()<Option<vec<int>>>` 三段 `>` 的类型扫描/返回标注。
- v4 回归 65 项。

## v4.0 类型扫描修复嵌套 `>>` 与 Option 返回标注

- `stage1b/parser.mud`：`__cur_text` 在扫描游标遇到未拆分的 `>>` 时返回
  首个 `>`，修复 `lmb(...)<Option<int>> { ... }` 等嵌套自定义类型在
  lambda 检测/类型扫描阶段被误判为类型集合失败的问题。
- 新增 option_return / bad_option_return 用例；v4 回归 64 项；140 项回归
  与自编译通过；seed fixpoint 验证。

## v4.0 match 模式与 subject 类型检查

- `stage1b/typecheck.mud`：match subject 类型已知时，严格上下文检查字面量
  模式类型兼容（int/float 互通，nullable 允许 str/null 模式），不匹配报
  `type mismatch: match pattern (...) for (...)`。
- 新增 match_ops / bad_match_pattern；v4 回归 62 项；140 项回归与自编译
  通过；seed fixpoint 验证。

## v4.0 严格 std 迁移进度：gc / type

- 新增 strict_std_type 用例：`std/core/type` 与 `std/core/gc` 在
  `--strict-std` 下通过严格检查；其余 std/core 模块依赖泛型/动态容器实现，
  待后续迁移。
- v4 回归 60 项。

## v4.0 `--strict-std` 严格检查 std 模块

- `stage1b/nblc.mud`：新增隐藏选项 `--strict-std`（`strict=2`）。
- `stage1b/typecheck.mud`：`strict_all == 2` 时对 `std/` 模块也启用严格检查，
  用于逐模块迁移 std（未解析类型/失配会报 strict module 错误）。
- 新增 strict_std_gc 用例（gc 模块已为类型化 c_bind，可通过严格检查）；
  v4 回归 59 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 静态库 GC 栈基址说明与测试

- `stage1b/emit_c.mud`：lib 头文件注释提示调用方在可能触发 GC 时于
  `nb_startup` 后调用 `nb_gc_set_stack_base(&argc)`。
- static_lib 测试新增 `gc_count` 导出（启用 GC、分配数组并 collect），C
  调用方设置栈基址后验证 `gc.count() > 0`。
- v4 回归 58 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 io 常量字段静态类型

- `stage1b/typecheck.mud`：`io.stdin` / `io.stdout` / `io.stderr` 字段访问
  按模块 tid 识别并返回 int；新增 bad_io_field 反例并扩展 io_ops。
- v4 回归 58 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 GC 未初始化栈基址保护

- `runtime/nbrt_gc.c`：`nb_gc_collect` 在 `nbx_stack_base == NULL` 时直接
  返回 0（不执行收集）。stage0 编译器冻结不生成 `nb_gc_set_stack_base` /
  `nbx_globals` 注册，旧二进制开启 GC 时不再因缺根误回收；stage1b 生成的
  程序仍正常启用 GC。
- `spec/12` 增加兼容性注记；stage0 二进制 `NB_GC=stress` 不再崩溃，
  stage1b 二进制 `NB_GC=stress` 正常；v4 回归全过。

## v4.0 GC 对象表基数排序

- `runtime/nbrt_gc.c`：每次收集构建对象地址表时用 O(8N) 基数排序替代
  `qsort`（按指针字节 8 趟计数排序），保持二分查找区间语义；`gc_cmp` 移除。
- v4 gc/gc_stress 通过；140 项回归与自编译通过。

## v4.0 性能护栏自动检查

- `tools/bench.py`：新增 `--guardrail PCT`，当 min 或 median 相对基线超过
  PCT% 时返回非零；Android 实测 `--reps 2 --guardrail 25` PASS（21%）。
- 不影响默认 bench 输出与退出码。

## v4.0 `--strict` 未解析类型检测

- `stage1b/typecheck.mud`：记录每个模块的类型节点区间；严格模式下对区间的
  var 类型在约束求解后检测仍未解析者，报
  `type mismatch: strict module has N unresolved type(s)`。
- 新增 strict_unres 用例；v4 回归 57 项；140 项回归与自编译通过；seed
  fixpoint 验证。

## v4.0 `Option<T>` 值类型与 `io.read_byte_opt`

- `stage1b/std/core/option.mud`：新增 some/none/is_some/is_none/unwrap/unwrap_or
  动态实现（record[has,value] 表示）。
- `stage1b/parser.mud`：类型语法支持 `Option<T>`（扫描/解析/格式化）。
- `stage1b/typecheck.mud`：新增 option kind、B_OPTION、统一/合并/兼容/occur
  检查、`__option_call` 模块调用签名，以及 `io.read_byte_opt -> Option<int>`
  签名；新增模块 tid 字段。
- `stage1b/std/core/io.mud`：新增 `read_byte_opt`（保留旧 `read_byte` null
  行为，避免破坏既有 140 项回归）。
- 新增 option_ops / bad_option_type / bad_option_unwrap / read_byte_opt；
  v4 回归 56 项；basic/control IR 快照更新；seed fixpoint 验证。

## v4.0 `for let x<T>` 循环变量标注

- `stage1b/parser.mud`：`for` 循环变量名后支持可选的类型/类型集合标注
  （`for let x<int> in a`），纳入 AST 格式化。
- `stage1b/typecheck.mud`：循环变量标注与迭代元素类型做硬兼容检查，多类型
  集合检查元素 kind 是否在集合中；未知/var 时采用标注类型。
- 新增 `for_annot` / `bad_for_annot`；v4 回归 52 项；140 项回归与自编译
  通过；seed fixpoint 验证。

## v4.0 GC 压力模式 `NB_GC=stress` 自动化

- `runtime/nbrt_gc.c`：新增 `NB_GC=stress` 环境模式（无需重新编译），每次分配
  触发一次完整收集，用于压力验证根扫描/精确遍历/空闲块复用。
- `tests/v4/run.py`：新增 `gc_stress` 用例，启用 GC 后在每次分配即收集模式下
  执行字符串格式化循环并校验输出；运行器 `run()` 支持自定义环境变量。
- v4 回归 50 项；140 项回归（golden 不含 runtime .c 变更）与自编译通过；
  seed fixpoint 验证。

## v4.0 静态库 str / handle 裸 C ABI

- `stage1b/emit_c.mud`：`nb_lib_<module>_typed_<name>` 支持单类型
  `str`/`handle` 参数与返回：`str` 参数 `const char *` 转入时拷贝为
  nblang str，`str` 返回 `char *`（调用方 free），`handle` 签名 `void *`。
- `runtime/nbrt.h` / `nbrt_ffi.c`：新增 `nb_str_to_cstr(NbVal)`（malloc +
  NUL 拷贝）。
- static_lib 测试新增 `greet(str)->str` 与 `echo(handle)->handle` 验证；
  v4 回归 49 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 `vec<T>` 类型语法

- `stage1b/parser.mud`：类型语法新增 `vec<T>`（扫描、解析、格式化）。
- `stage1b/typecheck.mud`：`vec<T>` 按 std/core/vec 表示展开为
  `record[blocks: arr<arr<T>>, size: int]`，可直接标注 vec 变量并检查
  push/set/get/len 等方法元素类型。
- 新增 `vec_annot` / `bad_vec_annot`；v4 回归 49 项；140 项回归与自编译
  通过；seed 重新生成验证 fixpoint。

## v4.0 `--strict` 全局严格模式

- `stage1b/nblc.mud`：新增隐藏选项 `--strict`（不改变 `-h` 输出），贯穿
  `-c` / `-ir` / 编译 / `--lib`。
- `stage1b/typecheck.mud`：`analyze(order, strict_all)`；严格模式下对入口及
  所有非 `std/` 模块全程启用 strict 约束检查，失配在模块结束以
  `type mismatch: strict module has N mismatch(es)` 报错；std 模块保持兼容。
- 新增 strict_ok / strict_bad 回归；v4 回归 47 项；140 项回归与自编译通过；
  seed 重新生成验证 fixpoint。

## v4.0 GC 空闲块复用

- `runtime/nbrt_gc.c`：GC 增加按 16 字节对齐尺寸的 512 类空闲链表；回收对象
  不再立即 `free`，分配到同尺寸对象时直接复用（>8192 字节仍 `free`），降低
  频繁回收时 malloc/free 开销与碎片；`live` 字节统计保持按活跃对象计。
- v4 `gc` 用例（限额 100k、2 万次字符串分配）通过；140 项回归通过；
  `NB_GC=1000000` 运行编译器自编译通过；seed fixpoint 验证。

## v4.0 控制流条件与 for 元素静态化

- `stage1b/typecheck.mud`：`if` / `while` / `match` guard 条件在严格上下文
  做硬 int 检查；`for` 可迭代表达式硬检查 `str|arr`，且当迭代对象为具体
  `arr<T>` / `str` 时循环变量直接取元素类型 `T` / int。
- 新增 `flow_ops` / `bad_if_cond` / `bad_for_iter` 用例；v4 回归 45 项；140
  项回归与自编译通过；seed fixpoint 验证。

## v4.0 调用目标与参数个数严格检查

- `stage1b/typecheck.mud`：严格标注上下文下，调用非函数目标报
  `type mismatch: call target is not a function`；实参个数不匹配（无 rest）
  报 `type mismatch: call arity N != M`。
- 新增 `bad_arity` / `bad_call_nonfn` 用例；v4 回归 42 项；140 项回归与
  自编译通过；seed 重新生成验证 fixpoint。

## v4.0 标注模块内自动泛化调用

- `stage1b/typecheck.mud`：未标注 lambda 的调用点若出现不同具体标量实参
  （如 int/float 混合），跳过参数统一失配计数，避免标注模块因自动泛化调用
  被 `annotated module has N mismatch(es)` 拒绝；lower 仍按调用点类型集合
  生成特化。
- 新增 `auto_gen_strict` 用例（标注 `main` 调用未标注 `add` 的 int/float
  两次调用）；v4 回归 40 项；140 项回归与自编译通过；seed fixpoint 验证。

## v4.0 赋值与 return 严格检查

- `stage1b/typecheck.mud`：严格标注上下文下变量赋值（`x = v`）与
  `return v` / `return` 使用硬兼容检查，失配立即报 `type mismatch`。
- 新增 `bad_assign_annot` / `bad_return_annot` 用例；v4 回归 39 项；140 项
  回归与自编译通过；seed 重新生成验证 fixpoint。

## v4.0 下标读写静态检查

- `stage1b/typecheck.mud`：`a[i]` 读取对具体 `arr<T>` 直接返回 `T`、对 `str`
  返回 int，索引必须 int；`a[i] = v` 在严格标注上下文按 `arr<T>` 元素类型
  做递归兼容检查并报 `type mismatch`。
- 新增 `index_ops` / `bad_index_assign` / `bad_index_key` 用例；v4 回归 37 项；
  seed 重新生成并验证 fixpoint；140 项回归与自编译通过。

## v4.0 record 字段读写静态检查

- `stage1b/typecheck.mud`：严格标注上下文下：
  - 字段读取 `r.x` 遇到具体 record 形状无该字段时报 `type mismatch: record
    has no field ...`
  - 字段赋值 `r.x = v` 按字段类型做递归兼容检查，缺失字段报错；
  - 字段写索引仍记入 `field_types` 供 lower 静态偏移使用。
- 新增 `record_assign_ops` / `bad_record_assign` / `bad_record_unknown_dot`
  用例；v4 回归 34 项；seed 重新生成验证 fixpoint；140 项回归与自编译通过。

## v4.0 静态库符号隔离

- `stage1b/emit_c.mud`：lib 模式头文件 guard 改为按模块 mangled 生成
  `NBLANG_LIB_<module>_H`；初始化函数与所有 wrapper 加模块前缀
  `nb_lib_<module>_init/get_/call_/typed_`，避免多静态库链接与头文件包含冲突。
- 同步更新 `tests/v4` static_lib 调用方与 `spec/12`；seed 重新生成并验证
  fixpoint；140 项回归 + v4 31 项通过。

## v4.0 未标注函数调用点自动泛化

- `stage1b/typecheck.mud`：为未标注顶层 lambda 记录调用点实参类型；求解后
  若某形参出现多个有限标量类型（int/float/str），生成类型集合映射
  `auto_types`（按 `模块:行:列`）。
- `stage1b/lower.mud`：lambda 未显式标注时读取 `auto_types`，按推断出的
  类型集合生成多个特化实例；直接调用按实参静态类型选择特化。
- 新增 `auto_gen` 用例（未标注 `add` 同时 int/float 调用运行正确）；v4
  回归 31 项；140 项回归与自编译通过；seed 重新生成验证 fixpoint。

## v4.0 io / fs / gc 方法静态类型

- `stage1b/typecheck.mud`：识别 `std/core/io`、`std/core/fs`、`std/core/gc`
  模块调用并给出静态签名：
  - io: `read_fd/write_fd/open/close/isatty/environment/arguments/exit/
    panic/read_byte/read_line/read_all/write/say/print/executable_path`；
    `environment` / `read_line` 返回 `str?`，`read_byte` 暂返回 unknown；
  - fs: `file_exists(str)->int`、`read_file(str)->str`、`write_file(str,str)->null`；
  - gc: `enable/limit/collect/on/live/count`；
  - 参数类型在标注严格上下文检查。
- 新增 `io_ops` / `bad_io_arg` 用例；v4 回归 30 项；seed 重新生成并验证
  fixpoint；140 项回归与自编译通过。

## v4.0 vec 方法静态类型

- `stage1b/typecheck.mud`：识别 `std/core/vec` 调用：`new` 返回
  `record[blocks: arr<arr<T>>, size: int]`，`push/get/set/pop/to_array`
  按元素类型 T 检查并传播；`len` 返回 int、`reserve` 检查 int 计数。
  未具体化/旧动态代码保持兼容，标注严格上下文对元素失配报 `type mismatch`。
- 新增 `vec_ops` / `bad_vec_push` 用例；v4 回归 28 项；更新 basic/control
  IR 快照；seed 重新生成并验证 fixpoint；140 项回归通过。

## v4.0 string 方法静态类型

- `stage1b/typecheck.mud`：识别 `std/core/string` 模块调用并给出静态签名：
  `format/join/find/split/character_code/character/from_bytes/parse_int/
  parse_float/to_string/slice`；在标注严格上下文中检查 str/arr/int 参数，
  返回类型分别为 str/int/float/arr<str>。
- 新增 `string_ops` / `bad_string_arg` 用例；v4 回归 26 项；seed 重新生成
  并验证 fixpoint；140 项回归与自编译通过。

## v4.0 array / type 方法静态类型

- `stage1b/typecheck.mud`：识别 `std/core/array` 与 `std/core/type` 模块调用：
  - `array.filled` 返回 `arr<值类型>`；`len` 检查 str/arr/rec 返回 int；
    `at` 对 `arr<T>` 返回 `T`、对 str 返回 int；`set_at` 检查元素类型；
    `slice` / `grow` 保持数组元素类型；索引/容量必须 int；
  - `type.to_float` / `type.to_int` 检查数值实参并返回对应类型；
    `type.type_of` 返回 str。
  - 新增 `__check_mask`：对具体类型的非法实参直接报硬错误，动态 unknown
    仍走兼容路径。
- 新增 `array_ops` / `bad_array_index` 用例；v4 回归 24 项；seed 重新生成
  并验证 fixpoint；140 项回归通过。

## v4.0 record 方法静态类型

- `stage1b/typecheck.mud`：识别 `std/core/record` 模块调用：`field` /
  `set_field` 在字面量键且接收者为具体 record 形状时查找字段类型并做
  递归兼容检查（未知字段报 `type mismatch: record has no field ...`）；
  `has_field` 返回 int、`keys` 返回 `arr<str>`；动态键/未定形状保持兼容。
- 新增 `record_ops` / `bad_record_field` / `bad_record_unknown` 用例；
  v4 回归 21 项；seed 重新生成并验证 fixpoint；140 项回归通过。

## v4.0 map 方法静态类型 + 25% 护栏

- `stage1b/typecheck.mud`：识别 `std/core/map` 模块调用：`new` 返回带新
  类型变量的 map 结构；`put/get/has/remove/keys/len` 按 map 的 keys/vals
  元素类型检查键值，已具体化的 map 键/值失配报 `type mismatch` 硬错误；
  未具体化 map（旧动态代码）仍通过统一推断保持兼容。
- 新增 `bad_map_val` / `bad_map_key` 用例；v4 回归 18 项。
- Android 基准保持 min 18% / median 20%，满足恢复后的 25% 护栏。
- seed 重新生成并验证 fixpoint；140 项回归 + v4 18 项通过。

## v4.0 map<K,V> 标注 + Android 基准

- `stage1b/typecheck.mud`：`map<K,V>` 标注按 std/core/map 的表示形状
  展开为结构记录 `record[keys: arr<K>, vals: arr<V>, slots: arr<int>, size: int]`；
  `arr` 统一/兼容中把元素类型 `null` 视作空数组占位（std map 初始化
  `array.filled(0,null)`），同时保留规则可检查非空数组。
- `tests/v4` 新增 `map_annot` / `bad_map_annot` 用例；回归 16 项。
- Android aarch64/Termux 基准（`tools/bench.py --reps 3`）：自编译 min
  0.176 s vs stage0 Python 0.972 s = 18%（median 20%），低于 50% 护栏。
- seed 重新生成并验证 fixpoint；140 项回归 + v4 16 项通过。

## v4.0 GC 完全按 kind 遍历 + keycache 根修复

- `runtime/nbrt_data.c`：`nb_keys` 的静态 keycache `master` 数组通过
  `nb_gc_add_root` 注册为 GC 根（此前未注册，GC 开启时可能被回收）。
- `runtime/nbrt_gc.c`：BLOB 不再保守扫描对象负载；堆对象全部按 kind 精确
  遍历（栈根仍保守扫描）。新增内部 `nb_gc_add_root`。
- 验证（Android aarch64/Termux）：`NB_GC=10000000` 自编译 stage1b 通过；
  `tests/v4` gc 用例增加 record.keys 跨 GC 回归；140 项回归 + v4 14 项通过。

## v4.0 标注类型解析延迟检查

- `stage1b/typecheck.mud`：新增延迟检查队列 `checks`；对单类型标注绑定和
  非泛型标注函数的返回值，在约束求解后确认实际类型已解析（非 unknown/var），
  否则报 `unresolved/mismatched type`；类型集合泛型函数跳过该检查以保留
  多态特化。
- 验证（Android）：v4 14 项、140 项回归通过；seed 重新生成并验证 fixpoint。

## v4.0 标注模块严格 mismatch 统计

- `stage1b/typecheck.mud`：增加 `mod_mismatches` / `mod_has_ann` 统计；
  在标注上下文内发生的类型 mismatch 会累计到当前模块，模块分析结束时对
  “含类型标注且严格上下文出现 mismatch”的模块补充硬错误；未标注/旧代码
  兼容路径不受影响。
- 验证（Android aarch64/Termux）：v4 14 项、140 项回归通过；seed 重新
  生成并验证自编译 fixpoint；`NB_GC=1000000` 自编译通过。

## v4.0 标注上下文运算符静态检查

- `stage1b/typecheck.mud`：新增 `strict` 上下文计数；在带类型标注的 lambda
  函数体以及带标注绑定的初始化表达式内，算术/位运算/比较/索引操作数类型
  不符直接产生 `type mismatch` 硬错误（未标注旧代码仍保持 T2a 推断）。
- 新增 `tests/v4` bad_op 用例验证 `lmb(let x<int>)<int>{x + "s"}` 报错；
  seed 重新生成并验证 fixpoint；140 项回归 + v4 14 项通过。

## v4.0 递归标注兼容性检查

- `stage1b/typecheck.mud`：新增 `__compat` 递归比较（arr 元素、record 字段、
  fn 参数/返回、nullable 提升），`__unify_hard` 在结构不匹配时给出
  `type mismatch` 硬错误（此前 `arr<int>` vs `arr<str>` 这类只比较顶层 kind
  会漏报）。
- `tests/v4` 增加 `bad_arr_annot` 与 `complex_annot`（arr/record/fn 组合标注）
  用例；seed 重新生成并验证 fixpoint；140 项回归 + v4 13 项通过。

## v4.0 GC 精确堆遍历（阶段）

- `runtime/nbrt_internal.h` / `nbrt_gc.c`：GC 对象头增加 kind
  （BLOB/STR/ARR/REC/SCOPE/CLOSURE/HANDLE/SHAPE）；堆遍历按 kind 精确追踪
  结构字段与 NbVal 子值，BLOB 保留保守字扫描兜底；全局根按 NbVal tag 标记。
- 分配器新增 `nbx_arena_alloc_kind` / `nbx_gc_alloc_kind`；字符串、数组、
  记录、形状、作用域、闭包、handle 构造器传入 kind。
- 修正构造器半成品窗口：先置 `slots`/`vals`/`shape`/`names` 为 NULL 再分配
  子缓冲，避免 GC 在构造中途按 kind 遍历未初始化指针。
- 验证：`NB_GC=1000000` 自编译 stage1b 源码通过；140 项回归 + v4 11 项通过。

## v4.0 静态库裸标量 ABI

- `stage1b/emit_c.mud`：lib 模式扫描入口模块 AST，对单类型 `int`/`float`
  标注的导出 lambda 生成 `nb_lib_typed_<name>(int64_t/double ...)` 裸 C
  标量包装：内部装箱实参、经 boxed `nb_call` 调用、解箱返回值；同步生成
  头文件声明。
- `tests/v4` static_lib 用例增加 `nb_lib_typed_inc(41)==42` 验证；seed 重新
  生成并验证自编译 fixpoint；140 项回归 + v4 11 项通过。

## v4.0 静态库输出

- `stage1b/nblc.mud`：新增 `--lib`（不进 usage，不要求入口导出 main），编译
  为无 `main` 的 C 并写出 `<output>.h`；`run_compile_lib` 生成入口 export 的
  `nb_lib_init` / `nb_lib_get_*` / `nb_lib_call_*` 封装。
- `stage1b/emit_c.mud`：lib 模式生成模块初始化封装、GC 根注册与 C 头文件声明。
- `build.py --static-lib`：调用 nblc `--lib`，编译库对象 + runtime 对象并归档
  为 `.a`；保留头文件；不链接可执行文件。
- `tests/v4` 新增 `static_lib` 用例：C 程序链接 `.a` 调用导出 add（int/float
  两种单态化调用）验证 ABI；seed 重新生成并验证 fixpoint。

## v4.0 跨模块单态化

- `stage1b/lower.mud`：导出表新增 `export_specs`（模块名 → export 名 →
  类型键特化表）；`__spec_target` 同时支持 `m.f(args)` 跨模块调用按实参静态
  类型选择特化；模块级 `fn_specs` 随 export 传播。
- 验证：跨模块 `m.add(1,2)` / `m.add(1,2.5)` 运行正确；seed 重新生成并
  验证自编译字节一致；140 项回归 + v4 10 项通过。

## v4.0 可空引用 — T? 类型检查

- `stage1b/parser.mud`：可空类型只允许引用类型（`str?` / `arr<T>?` /
  `record[...]?` / `fn...?` / `handle?`），`int?`/`float?`/`null?` 报语法错误。
- `stage1b/typecheck.mud`：新增 `nullable` 类型节点、引用提升/与 null 统一、
  `__fully` 递归支持；标注绑定可检查 `str? = null` / `str? = "ok"`，
  非引用/null 不匹配为硬错误。
- `tests/v4` 增加 nullable 与 bad_nullable 用例；seed 重新生成并验证 fixpoint。

## v4.0 单态化 — 有限类型集合按调用点特化

- `stage1b/typecheck.mud`：类型集合形参按允许类型集合检查实参（不再把第一个
  调用点绑定成单一类型）；返回类型集合检查尾表达式/返回值成员；标注函数
  记录 `allowed` 集合并在调用点给出 `type mismatch` 硬错误。
- `stage1b/lower.mud`：对带多类型集合形参的 lambda 按允许类型笛卡尔积生成
  多个特化函数体（`fn_<id>`）；直接调用根据实参静态类型（字面量、显式转换、
  已去装箱局部/简单算术）选择特化；`Entry.fn_specs` 保存类型键到函数名映射；
  无静态类型/逃逸调用仍走基础闭包路径。
- `tests/v4` 增加单态化运行用例与集合实参越界负例；seed 重新生成并验证
  自编译字节一致；140 项回归 + v4 8 项全过。

## v4.0 GC — 保守标记-清除运行时

- 新增 `runtime/nbrt_gc.c`：默认关闭的可选 GC，`NB_GC` 环境变量或
  `std/core/gc.enable()` 开启；保守扫描对齐后的 C 栈 + setjmp 寄存器、
  模块记录/顶层全局根、旧 arena 块与堆对象负载；非移动标记-清除，逐个
  free 不可达对象。
- `runtime/nbrt_core.c`：分配快路径加 GC 开关分支、栈上界初始化、旧 arena
  扫描钩子；`nb_startup` 读取 `NB_GC`。
- `emit_c` 生成 `nbx_globals` 根数组并在 `main` 注册、设置栈上界；
  `lower` 导出模块顶层全局名；`tools/split_c.py` 支持根数组拆分。
- 新增 `std/core/gc.mud`（所有 stage 的 std 副本）与 `tests/v4` GC 用例；
  全套 140 项 + v4 6 项通过；`-DNBX_GC_STRESS` 下 GC 用例通过。

## v4.0 基础（stage1b）— 静态类型语法、显式转换、stage std 与 C 种子

- 新增 `spec/12-v4-static.md`：类型后缀 `<T>` / 类型集合、`lmb` 三括号任意
  顺序、有限类型集合按调用点特化（规范）、无 Any/可空引用/C 风格转换、
  GC 设计、stage 目录与默认搜索路径、C 种子构建链。
- `stage1a/` 冻结旧动态实现；`stage1b/` 为 v4 演进目录；`std/` 移入
  `stage0/std`、`stage1a/std`、`stage1b/std`。`stage1b` 编译器默认按自身
  可执行路径推导 stage 根并搜索其 `std/`，另加 `runtime/nbrt.h` 所在父目录。
- 新增 runtime 原语 `nb_executable_path` 与 `io.executable_path`。
- `stage1b/lexer.mud` 支持 `?`；`stage1b/parser.mud` 支持：
  - `let/var/param` 后缀类型标注、记录/数组/map/fn/可空类型语法；
  - `lmb` 的 `()`、`{}`、`<>` 三段任意顺序；
  - 表达式后缀显式转换 `expr<T>` 及 `<...>` 与比较的上下文消歧；
  - AST `Cast`、`Type` 节点与格式化输出。
- `stage1b/typecheck.mud` 对固定标注做静态检查（绑定/参数/返回/调用实参/
  转换）；新增 `hard_errors` 并在 `stage1b/nblc.mud` 转为编译错误；未标注
  代码保持 T2a 推断、不启用拒绝。
- `stage1b/lower.mud` 支持 `Cast`（int/float 去装箱转换 + 引用 tag 检查），
  并利用单类型 `int`/`float` 标注对 localized 参数/局部量去装箱。
- 新增 `stage1b/build_seed.py` 与提交的 `stage1b/seed/nclc.c`；种子可独立
  用 cc + runtime 构建并自编译复现同一 C 文本。
- 版本号：stage1b `VERSION = "0.4.0"`；stage0/stage1a 保持旧版本。
- 注：v4 的完整有限类型集合单态化、全量无 Any 迁移与 GC 尚未在本轮完成；
  当前实现是 v4 语法/前端/类型检查/去装箱基础，旧动态后端仍用于未标注代码。

## v3.64 — T3 非逃逸 record 字面量栈分配

- localized 函数顶层 `let r = record[...]` 且 `__name_escapes` 判定 `r` 只
  作为 Field receiver 使用时，改为 C 栈上的 `NbRec` + `NbVal[N]` 布局
  （`NbRec r_r; NbVal r_v[N];`），构造点直接写字段并令绑定 `NbVal` 指向
  栈结构（`nbx_rec_val`），省掉 arena 分配；逃逸/var 仍走堆分配。
- 通用 AST 逃逸扫描复用 `std/core/type`/`std/core/record`（与 modules 同一
  套反射遍历）；出现任何非 Field receiver 的 Sym（传参、赋值、返回、容器、
  调用等）即视为逃逸。
- 实测：自编译耗时基本持平（0.121–0.127 s，栈分配命中点很少）；现有
  record/shape 测试全过；`tests/run.py --nblc` 140 passed（3 个快照更新）。
- **版本号**：stage1 `VERSION = "0.3.64"`（`nblc -v` = `nblc 0.3.64`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`。

## v3.63 — format 快路径单次校验 + type_of 缓存 + map 私有 is_str + 无预填构造

- **format_fast 合并扫描**：`nb_format_fast` 把校验/占位符计数/总长度计算
  合成一趟（再一趟拷贝），合法路径从多趟扫描降为两趟；非法模板仍回退原
  nblang 实现。
- **`type_of` 共享静态字符串**：`nb_type_of` 返回静态 `NbStr` 引用
  （`nb_str_ref`），不再每次调用分配；`std/core/map.mud` 的 `__hashed`
  改用私有原语 `nb_is_str`（直接判 tag），避免 map 每次操作都做
  `type_of` + 字符串比较；`nb_is_str` 加入原语直调表。
- **无预填字面量构造**：Record/Array 字面量与模块导出记录改用
  `nb_rec_new_shape_u`/`nb_arr_new_u`（不先填 null），随后每个字段/元素
  都会覆盖，省一轮初始化写。
- **实测**：stage1 自编译 min 0.126→0.121 s、中位 0.128→0.125 s（约 -3%）；
  生成 C 约 1.36 MB；`tests/run.py --nblc` 140 passed（2 个 golden 快照
  更新）、stage0 136+2 skipped。
- **版本号**：stage1 `VERSION = "0.3.63"`（`nblc -v` = `nblc 0.3.63`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`。

## v3.62 — T3 静态字段写 + 字面量内联写入 + nb_len/nb_to_int 裸返回

- **静态字段写**：typecheck 在 `Assign` Field 接收者为具体 `rec` 时把字段
  下标记入 `field_types`（未绑定 receiver 进 `pending_fields`）；lower
  命中发射 `nbx_rec_set_at(recv, k, val)`（检查 tag/下标/frozen），未命中
  仍走 `nb_set_field_c`。
- **字面量内联写入**：Record/Array 字面量与模块导出记录构造改用 inline
  `nbx_rec_put_u`/`nbx_arr_put_u`（直接写槽位，省外部调用与边界检查）。
- **裸 int 原语返回**：类型化表达式对 `nb_len`/`nb_to_int` 单参直调返回
  裸 int（`nbx_len_i`/`nbx_to_int_i`），`i < array.len(xs)` 等比较/循环
  条件全程裸整数。
- **实测**：stage1 自编译 min 0.130→0.125 s、中位 0.137→0.131 s（约 -4.5%）；
  生成 C 约 1.36 MB；`tests/run.py --nblc` 140 passed（4 快照更新）、
  stage0 136+2 skipped。
- **版本号**：stage1 `VERSION = "0.3.62"`（`nblc -v` = `nblc 0.3.62`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`。

## v3.61 — T3 去装箱范围扩展 + vec.to_array / string.format 私有原语

- **扩展局部去装箱**：`__simple_expr_ty` 识别字面量、已去装箱局部 Sym、
  裸算术/一元负/比较/逻辑，以及已知返回 int/float 的原语调用；编译器自编译
  裸 int 局部量 168→215。
- **vec.to_array C 原语**：`std/core/vec.mud` 私有绑定 `nb_vec_to_arr`，
  runtime 一次循环拷贝 blocks[bi][bj]（越界/tag 检查保留），去掉 nblang
  双层 `__at`/`__set_at` 循环。
- **string.format 快路径**：新增私有原语 `nb_format_ok`（模板结构+占位符数
  校验）与 `nb_format_fast`（C 单次扫描拼装，支持 `{{`/`}}`/`{}`），合法时
  先 `to_string` 实参再快路径；非法模板回退原 nblang 实现保留 panic 语义。
  `nb_vec_to_arr`/`nb_format_ok`/`nb_format_fast` 加入原语直调表。
- **实测**：stage1 自编译中位 0.145→0.142 s（约 -2%），生成 C 约 1.42 MB；
  `tests/run.py --nblc` 140 passed（4 个快照 + `panic_format.err` 行号更新）、
  stage0 136+2 skipped。
- **版本号**：stage1 `VERSION = "0.3.61"`（`nblc -v` = `nblc 0.3.61`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`。

## v3.60 — T3 c_bind 原语直调 + 裸下标访问（nbx_at_i/nbx_set_at_i）

- **原语符号跟踪**：`Entry.cb_sym` 记录 `c_bind_func` 的原语名（仅全 `value`
  参数且返回 `value` 的绑定，以及 `nb_set_at`）；模块导出表 `export_sym`
  跨模块共享。`__all_value_params` 把含其它角色/返回值的绑定排除，保持
  glue 做角色转换。
- **direct call**：已知原语且实参个数匹配时，lower 直接发射
  `result = nb_at(a, b);` 等 C 调用（或 `nb_set_at(a,b,c); result=nb_null()`），
  省掉 `nb_c_..._gN` glue 包装、arity 检查与 `aN[]` 实参数组；arity 不匹配
  回退 glue 保留原 `arity:` panic。
- **裸下标快路径**：`nb_at` / `nb_set_at` 的第二实参若为裸 int（来自去装箱
  局部量/字面量/裸算术），发射 `nbx_at_i(arr, idx)` / `nbx_set_at_i(arr, idx, v)`；
  数组下标表达式 `a[i]` 同样。新增 inline 辅助函数，保持 tag/越界 panic
  文本与原语一致。
- **实测**：stage1 自编译 min 0.135→0.129 s、中位 0.137→0.132 s（约 -3.5%）；
  生成 C 约 1.41 MB；RSS ~137 MB；`tests/run.py --nblc` 140 passed（4 个快照
  更新）、stage0 136+2 skipped。
- **版本号**：stage1 `VERSION = "0.3.60"`（`nblc -v` = `nblc 0.3.60`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`。

## v3.59 — T3 去装箱第一步：字面量初始化的局部 int/float 裸 C 类型

- **lower 值带类型 `ty`**：`ty=0` boxed `NbVal`，`ty=1` `int64_t`，`ty=2`
  `double`；新增 `__lower_typed` + `__lower_expr` 包装（需要 `NbVal` 时由
  `__box_value` 包回 `nb_int`/`nb_float`）。
- **去装箱局部量**：localized 函数（无嵌套 `lmb`）里顶层 `let`/`var` 初始化
  式为整/浮点字面量时，C 声明用 `int64_t`/`double`；读写裸值；未初始化读
  保留 `nbx_lget_i/f(...,0,name)` panic；`let` 赋值仍 panic `immutable: name`。
- **裸类型表达式**：整数 `+ - *`、一元 `-`、整数比较（嵌套/与 boxed 值比较
  走 `nbx_cmp_ib`，保持混合数值/字符串/ref 的原有运行期语义）；`if`/`while`
  裸 int 条件直接判真。赋值写入去装箱绑定经 `nbx_unbox_i/f`。
- **实测**：stage1 自编译生成 C 有 168 个裸 int 局部、434 处裸运算；自编译
  0.128–0.136 s 与 v3.58 基本持平；用户侧纯整数循环探针（20M 次 while）
  运行 5.24→4.82 ms（约 -8%）；`tests/run.py --nblc` 140 passed（4 个快照
  更新）、stage0 136+2 skipped。
- 说明：当前只做局部量第一步，形参/返回值/跨函数/数组与调用边界仍 boxed；
  `var` 换类型等类型错误程序在写入时会因解箱 panic（属于 `11-types.md`
  规定的类型错误，T2b 诊断尚未开启）。
- **版本号**：stage1 `VERSION = "0.3.59"`（`nblc -v` = `nblc 0.3.59`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`、
  `docs/types-plan.md`。

## v3.58 — 静态函数别名传播（`let g = f` / `let g = m.f` 直调）

- `Entry` 新增 `fn_ref`（字符串 `fn_<id>`，初始 null）；模块顶层 `let` 降级
  时若初始化式是 `Sym`（同模块顶层函数）或 `Field`（`m.f` 模块导出顶层
  函数），传播 `fn_id`/`fn_ref`；`__direct_fn` 命中 `fn_ref` 同样直调
  `fn_<id>(NULL, argv, argc)`；模块导出收集 `export_fn` 时也传播别名。
- 例：`let say = io.say; say(...)` 现在生成 `fn_24(NULL, a2, 2)` 而不是
  `nb_call(...)`。仅 `let` 别名传播，`var` 与局部 lambda 仍走 `nb_call`。
- 实测：自编译 min 0.126→0.125 s、中位 0.136→0.134 s（约 -1.5~2%），
  `tests/run.py --nblc` 140 passed（无快照 diff），stage0 136+2 skipped。
- **版本号**：stage1 `VERSION = "0.3.58"`（`nblc -v` = `nblc 0.3.58`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`。

## v3.57 — 延迟字段定址（pending_fields）+ 收窄冲突清理范围

- **延迟字段定址**：`__field` 遇到接收者类型仍是未绑定 var 时（典型是
  函数形参，单遍分析时函数体先于调用点），把 `(recv_type, field, 模块,
  行, 列)` 记入 `pending_fields`；所有模块分析完、`__solve_rules` 解完
  重载规则后，再解析类型，若得到具体 `rec` shape 且含该字段就写入
  `field_types`。调用点统一出具体 shape 的形参字段也能静态定址。
- **收窄 `__poison` 范围（v3.56 后续）**：只在冲突涉及 `rec` 形状时清理
  变量类型（kind 冲突含 rec、rec 字段数/字段名顺序不一致），不再因
  普通 mask/occurs/非 rec kind 冲突清掉变量；v3.56 的 `var` 换形状
  错编译仍被阻止（探针 `r.x` 保持 `nb_field_c` 按名查找）。
- **效果**：stage1 自编译生成 C 里 `nb_field_c` 调用点 1397→1102、
  `nbx_rec_at` 240→550；生成 C 1.41→1.35 MB；自编译 min 0.132→0.128 s
  （中位 0.141→0.137 s）；`tests/run.py --nblc` 140 passed（basic/control
  的 `-ir` 与 golden/modules 快照按新静态定址更新）；RSS 约 129 MB。
- **版本号**：stage1 `VERSION = "0.3.57"`（`nblc -v` = `nblc 0.3.57`）。
- 文档：`spec/11-types.md`、`spec/changelog.md`、`README.md`。

## v3.56 — 推断约束冲突时清理变量类型（T3 字段定址健全性）

- 背景：T2a 的 `__unify_d` 在 var 已绑定第一个具体 rec shape 后，后续赋值/
  统一遇到不同字段顺序时只返回 `unknown`，但原 var 结点仍指向旧 shape；
  T3 字段定址会据此把 `var r = record[x:1,y:2]; r = record[y:3,x:4]; r.x`
  静态化成下标 0（读到 y 的值），而旧运行期按名查找会读 x。虽然这是
  `11-types.md` 规定的类型错误（T2b 诊断未开启），但不应静默错编译。
- 修复：新增 `__poison`，在 mask 冲突、occurs check、kind 冲突、rec 字段
  数/字段名顺序不一致时，把参与冲突的 var 结点 `a` 置为 `T_UNKNOWN`；
  var-var 掩码交集为 0 也返回 `unknown` 并清掉两边。
- 效果：冲突后的字段访问退回运行期按名查找（语义与旧编译器一致）；
  编译器自身可静态定址的字段略减（生成 C 1.39→1.41 MB），自编译耗时
  0.134–0.137 s 与 v3.55 持平，RSS 约 129 MB；
  `tests/run.py --nblc` 140 passed、stage0 136+2 skipped。
- **版本号**：stage1 `VERSION = "0.3.56"`（`nblc -v` = `nblc 0.3.56`）。
- 文档：`spec/11-types.md`、`spec/changelog.md`、`README.md`。

## v3.55 — T3 静态调用：模块顶层函数直调（去掉热路径 nb_call）

- **lower 记录模块顶层 lambda 目标**：`Entry.fn_id` 记录模块顶层
  `let f = lmb ...` 的函数编号；`__lower_module` 建 `export_fn` 表（模块名 →
  export 名 → `fn_<id>`）；lower 跨模块共享该表，依赖在前所以总能查到。
- **直调**：`__lower_call` 在 `__direct_glue` 未命中时查 `__direct_fn`：同模块
  Sym（顶层 let lambda）或 `m.f`（模块导出顶层 lambda）直接发射
  `fn_<id>(NULL, aN, argc)`，IR 用既有 `dcall` 形式。依据 v3.52 模块绑定都是
  C 全局、顶层闭包不需要 env；局部 lmb / var 仍走 `nb_call`。
- **实测**：自编译 0.141→0.131 s（-7%，min），`bench.py` vs CPython
  **28–29%**；生成 C（stage1 自编译）1.56→1.39 MB；源码里 `nb_call` 调用点
  2831→311；`tests/run.py --nblc` 140 passed（4 个基本/控制/golden 快照因
  codegen 改变已更新）；峰值 RSS 约 129 MB。
- **版本号**：stage1 `VERSION = "0.3.55"`（`nblc -v` = `nblc 0.3.55`）。
- 文档：`spec/09-lowering.md` §5.13、`spec/changelog.md`、`README.md`、
  `docs/types-plan.md`。

## v3.54 — T3 首个消费方：类型推断字段静态定址（推断默认接入编译流水线）

- **类型推断默认接入**：`stage1/nblc.mud` 重新 import `typecheck`，前端
  validate 之后运行 `typecheck.analyze(order)`（摘要挂在 `front.types`；`-V` 输出
  `types: ...` debug 行）。`lower.lower(order, release, field_types)` 接收推断
  产出的字段下标表。
- **字段静态定址（T3.2 第一步）**：`typecheck.__field` 在接收者类型解析为具体
  `rec` shape（含跨函数返回值的结构形状）时，按 `模块:行:列` 把字段下标记进
  `summary.field_types`；lower Field 分支查表命中即发射
  `nbx_rec_at(recv, k)`，跳过 `nb_field_c` 按名查找。例：
  `let make = lmb(){ record[a:1,b:2,c:3] }; let r = make(); r.c` 从
  `nb_field_c(r,"c",1,&cache)` 变成 `nbx_rec_at(r,2)`。未命中仍按名查找。
- **前提说明**：优化假设程序类型正确（`var` 换类型等是 `11-types.md` 规定的
  类型错误）；T2b 静态诊断尚未开启，T2a 遇到不匹配统一降级 unknown，不误用
  错误形状。
- **实测**：生成 C 体积（stage1 自编译）1.62→1.56 MB；自编译耗时
  0.122→0.145 s（+18%，推断运行 + typecheck 模块源码编译成本），
  `bench.py` vs CPython **27–30%**（35% 护栏内）；峰值 RSS 105→130 MB；
  `tests/run.py --nblc` 140 passed、stage0 136+2 skipped（生成 C/IR 快照未变）；
  anchor 重封 + chain OK。
- **版本号**：stage1 `VERSION = "0.3.54"`（`nblc -v` = `nblc 0.3.54`）。
- 文档：`spec/11-types.md`、`spec/09-lowering.md` §5.13、`README.md`、
  `docs/types-plan.md`。

## v3.53 — 构建工具多线程拆分编译（gcc 单文件 18 s → ~2 s；自编译 25% CPython）

- **不改 nblc 产物/接口**：nblc 仍然只生成单一 C 文本（fixpoint、golden、
  compare 语义完全不变）；新增外部构建加速器 `tools/split_c.py`，把生成的
  单 C 按结构化拆分并在编译期并行 gcc：
  - 头文件合并 includes/内嵌 nbrt.h，`nb_c_*`/`nb_v_*`（含 stage0 的
    `nb_wrap_*`）以 `static inline` 放头文件，保持跨模块内联水平；
  - `fn_*`/`init_*` 改外部链接并统一前置声明，按函数体大小均衡分到
    `part_NNN.c`；`nb_mod_*`/`nbx_g_*` 放 `globals.c`，`main` 与文件表放
    `main.c`；
  - 用线程池并行调用 `cc -c` 再链接（默认 16 路，可用 `NB_JOBS` 或 `-j`）。
- **接入**：`build.py`（默认用拆分编译，`--jobs`）、`bootstrap.py`（每轮
  link 走拆分编译，runtime 并行编译）、`tests/run.py`（runtime 并行编译、
  用例编译+运行线程池并行）、`tools/anchor.py`（chain/seal 编译同样走拆分）。
- **实测**：
  - stage1 生成 C（1.4 MB）gcc 编译 18.3 s → **约 2.1 s**（16 路并行）；
  - `bootstrap.py --from old` 全流程约 10 s；`anchor.py chain` 约 7.6 s；
  - split 编译出的 nblc 自编译 0.131–0.135 s → **0.101–0.107 s**（split 后
    gcc 按小 TU 优化，二进制更快），`bench.py` vs CPython 0.410–0.419 s
    为 **25%**（min/median 25%，35% 护栏内）；`tests/perf.py` 4 passed；
  - 全量测试 140/136 全过（`tests/run.py --nblc` 运行时间 56 s → ~26 s）。
- **版本号**：stage1 `VERSION = "0.3.53"`（`nblc -v` = `nblc 0.3.53`）。
- 文档：`README` 修订记录与构建说明；`docs/bootstrap.md` 增加多线程拆分编译
  一节；anchor 重封 + chain OK。

## v3.52 — 模块绑定放 C 全局变量 + 顺序初始化后读免检

- **模块顶层 `let`/`var` 全局化（T3 静态存储）**：每个模块 init 顶层绑定不再
  占模块作用域槽位，改为文件级 `static NbVal nbx_g_<mangled>_<k> = {NB_TAG_UNINIT, {0}};`；
  模块 init 与模块内函数（含嵌套闭包）直接读写全局变量，消掉函数里对外层
  模块绑定的 `nbx_sget(depth>0)`。模块 init 仍保留一个不再使用的 heap NScope
  作为 env 深度链占位；`export` 快照、`frozen` 模块记录语义不变。
  IR 文本不变（`slot_get`/`slot_set` 短名沿用），只有生成 C 变。
- **顺序初始化后的读免检**：本地变量/模块全局在 `let`/`var x = e` 语句降级
  完之后标记 `checked=1`，后续读直接读变量，不再调用 `nbx_lget` 的 uninit
  检查；初始化式内部对自身的读仍保留检查（`panic_uninitialized`）。块入口
  仍重置 `tag=NB_TAG_UNINIT`，循环多轮语义不变。
- **试过但回退**：字段访问 shape 指针缓存（`nb_field_s`，保留旧下标缓存 +
  shape 快路径）实测与旧 `nb_field_c` 打平（min 差 1.8%/median 好 1.3%，
  噪声内），为减少产物复杂度回退。
- **实测**（A/B v3.51→v3.52）：自编译 median 0.137→0.130 s（≈−5%），
  min 0.132→0.126 s；`bench.py` vs CPython 0.409–0.416 s → 0.131–0.135 s
  **32–33%**（≤35% 护栏）；峰值 RSS 108→104 MB；产物 B0 1.37→1.22 MB。
- **版本号**：stage1 `VERSION = "0.3.52"`（`nblc -v` = `nblc 0.3.52`）。
- **文档/快照**：`spec/09` §2.0 规则 5/6、§4 命名表；golden `shapes`/`modules`
  更新（IR 不变）；`tests/run.py --nblc` 140 passed；stage0 136+2 skipped；
  anchor 重封 + chain OK。

## v3.51 — T3 起步：无嵌套闭包函数的局部绑定放 C 局部变量（自编译 0.164→0.133 s，~34% CPython）

- **解析期**：`Lambda` 节点新增内部字段 `has_lmb`（函数体内含不含嵌套 `lmb`；
  不改变 `-ast` 与语义），供降级器判断函数内绑定会不会被闭包捕获。
- **降级器**：`has_lmb=0` 的函数，其参数、顶层 `let`/`var` 以及各块内绑定不再
  走 `NScope` 槽位，直接声明为函数头 C 局部变量（`nbx_lv_*` / `nbx_lb_*`）：
  - 参数 `v = argv[i]`，其它局部声明为先 `tag=NB_TAG_UNINIT`，块入口执行
    `v.tag = NB_TAG_UNINIT`（循环多轮/重复执行语义与新槽位一致）；
  - 读：参数直接读 `v`，其它 `nbx_lget(&v, "x")`（保留 `uninitialized: x`）；
    写 `v = e`；给 `let` 赋值 `nbx_lset_ro(&v, e, "x")`（保留 `immutable: x`）；
  - 运行期仍保留一层**空** `NScope`（`nb_scope_stack(..., NULL, 0, NULL, NULL)`）
    以保持外层 `depth` 编号不变；含嵌套 `lmb` 的函数/块继续走原槽位/arena 规则。
  - 这消掉了自编译里约 2/3 的 `nbx_sget`/`nbx_sset` 槽位访问。
- **实测**（交错 A/B，v3.50→v3.51）：自编译 **0.164 → 0.133 s（−19%）**；
  `tools/bench.py` vs CPython **0.383–0.389 s → 0.129–0.133 s = 34%**（min/median
  均 34%，落在 35% 护栏内）；峰值 RSS 108 MB；产物 B0 1.57→1.37 MB。
- **版本号**：stage1 `VERSION = "0.3.51"`（`nblc -v` = `nblc 0.3.51`）。
- **文档/快照**：`spec/09` §2.0 规则 4、§4 命名表、§9 IR 注；`spec/04` Lambda
  `has_lmb` 实现注；IR `basic`/`control`、golden `shapes`/`modules` 更新；
  `tests/run.py --nblc` 140 passed；stage0 136+2 skipped；anchor 重封 + chain OK。

## v3.50 — `string.format` 减调用/减分配

- **`format` 模板扫描**：字面片段循环每次 `__at` 只取一个字节（原条件对同位置
  读两遍）；内部 `slice(...)` 包装改为直接 `array.slice(...)`（v3.48 后是
  `dcall` glue），去掉一层 `nb_call`（自编译 profile 里 `fn_1`/slice 消失）。
- **`nb_join_n`（新 runtime 原语，私有）**：`join_n(arr, count, sep)` 只连接
  前 `count` 个元素；`std/core/string.format` 末尾从
  `join(array.slice(__fmt_parts,0,count), "")` 改为 `__join_n(__fmt_parts, count, "")`，
  省掉每次 format 的数组分配/拷贝（自编译 18 万次 format 调用）。类型层面
  `typecheck.mud` 增加 `nb_join_n` 签名；规范 `02` §3.3 表加内部原语一行。
- **实测**：峰值 RSS **119 → 107 MB**（format 临时 slice 数组消失）；自编译
  相对 CPython 约 **34%**（min 34%/median 34%，0.155–0.163 s vs 0.459–0.479 s）。
- **版本号**：stage1 `VERSION = "0.3.50"`（`nblc -v` = `nblc 0.3.50`）。
- 快照：IR `basic`/`control`、golden `shapes`/`modules` 更新；`tests/run.py
  --nblc` 140 passed；stage0 136+2 skipped；anchor 重封 + chain OK。

## v3.49 — 已知形状 record 的字段静态下标 + `record.keys` shape 缓存

- **已知形状字段静态下标**：lowerer 在 `Entry.shape` 记下 `let r = record[...]`
  的字段名数组，`let a = r` 别名继承；读取 `r.f` 时字段下标编译期确定，直接
  降级成 `nbx_rec_at(r, k)`（跳过 `nb_field_c` 名字比较/缓存），找不到字段名或
  `var` 接收者退回原来的按名查找。字段赋值/模块记录路径不变。
- **`record.keys` shape 缓存**：`nb_keys` 按 shape 缓存字段名 `NbStr`（str 不可变，
  只建一次），每次仍返回新数组（只拷贝元素指针），消除 modules 反射遍历里
  重复构造字段名字符串的分配。若未来实现 GC，此静态缓存需登记为根。
- 版本号随步骤更新：stage1 `VERSION = "0.3.49"`；`nblc -v` 输出 `nblc 0.3.49`。
- 快照：IR `control.ir`、golden `shapes.c` 更新（生成 C 形状变但语义不变；
  用户确认 C 产物可以不同，只要最终效果一致）。
- 文档：`spec/09-lowering.md` §5.13 补充已知形状定址；README 修订记录。
- 验证：`tests/run.py --nblc` 140 passed；stage0 136+2 skipped；anchor 重封 +
  chain OK。

## v3.48 — 跨模块 c_bind 直调 + 模块记录冻结 + 版本号随修订更新

- **跨模块 `c_bind_func` 直调**（`09` §5.11）：lower 按依赖顺序记录每个模块
  "导出名 → 直接绑定的 glue" 表（`st.export_direct`）；调用点 `mod.f(...)` /
  `import("m").f(...)` 若 `f` 是 `let` 直接绑定 `c_bind_func` 的导出，就直接
  降级成 `dcall nb_c_..._gX`，省掉模块字段取值与闭包 `nb_call`。编译器源码里
  `array.at`、`type.type_of` 等海量调用受益；生成产物体积 B0 1.62 MB → 1.52 MB。
  IR 快照（`basic.ir`/`control.ir`）里 `call rec_at slot_get` + `nb_call`
  变成 `dcall ...`。
- **模块记录变为不可变快照（规范变更）**：`import("m")` 得到的模块记录 shape
  带 `frozen=1`（`NbShape` 新增第四个字段）；对模块记录（含别名）赋字段在运行时
  panic `immutable: module record`（普通 `rec` 字段仍可写）。`nb_set_field` /
  `nb_set_field_c` 检查 frozen；旧编译器生成的 3 字段 shape 静态初始化自动
  补 0（frozen=0），兼容旧产物。该规则保证跨模块直调不会被字段改写破坏。
  更新 `01` §记录/panic 表、`08` §2、`09` §5.11/§5.12/§7。
- **版本号随步骤更新**：`stage1/util.mud` `VERSION = "0.3.48"`（stage0 冻结在
  0.3.0，不再要求 `-v` 逐字一致；`04` §8 已注明）。`README` 的 `-v` 说明同步。
- **文档/测试**：golden `shapes`/`modules`、IR `basic`/`control` 更新；
  `tests/run.py --nblc` 140 passed，stage0 136+2 skipped；anchor 重封 + chain OK。

## v3.47 — 编译器源码去反射：解析后校验提速（自编译 0.176→0.160 s，46%→42%）

T2a 之后按计划做不依赖全推断的编译器自身优化，两个纯编译器源码改动（语言、
生成的 C、runtime ABI 均不变，`compare.py --ref old` 171 项 0 差异）：

- **parser 整数越界检查**：原来 `__check_int_literals` 在解析后对整棵 AST 做
  一遍 `record.keys` + `type_of` 反射遍历；改为解析期把创建的 Int 节点登记在
  `st.ints`，解析完按登记顺序（=源码/前序顺序）检查 `big != 0`。一元负号折叠
  `-9223372036854775808` 时把被折掉的旧节点 `big` 清 0，避免误报；`big=2`
  不折仍报错。诊断位置/顺序与旧版逐字一致（合成用例对比过）。
- **modules 解析后校验合并**：原来 `validate_imports` 与 `validate_cross_module`
  各自对整棵 AST 反射遍历一遍；合并为单趟 `__walk_collect` 同时收集 Import 与
  Field 节点，`validate_module` 先报 import 位置错误再报跨模块字段错误，
  错误顺序与 stage0/旧版一致。`__walk_kind`、`validate_imports`、
  `validate_cross_module` 删除（内部实现，未导出）。
- parser 也不再依赖 `std/core/{record,type}`（少两个模块 init）。

实测（Windows，同机 CPython 0.378 s）：自编译 **0.160 s（42%）**（原 0.176 s /
46%），峰值 RSS **139 → 120 MB**（少两次整树反射：keys 数组/字段名字符串与
临时记录），调用栈峰值 86→61 KB。`tests/run.py --nblc` 140 passed；stage0
136+2 skipped；compare 171 项 0 差异；anchor 重封 + chain OK。

## v3.46 — T2a 解耦：类型推断移出默认编译路径

v3.45 把 typecheck 编进 nblc 只增加了默认编译成本（源码 +1000 行 → 默认自编译
0.176→0.205~0.217 s、峰值 RSS 139→164 MB），**没有带来任何编译后优化**——类型
信息还没有消费方。修正：`stage1/nblc.mud` 不再 import typecheck，新增独立
入口 `stage1/tc.mud`（手动跑推断/统计/错误列表，不参与默认流水线）。
默认自编译回到 **0.173 s（CPython 46%）**、峰值 RSS ~139 MB；`typecheck.mud`
保留，待 T3（静态调用/字段常量偏移/去装箱/逃逸分析）消费后并回主流程再开 T2b
诊断。`tests/run.py --nblc` 140 passed；stage0 136+2 skipped；compare 170 项
0 差异；anchor 重封 + chain OK。

## v3.45 — T2a：整程序类型推断（推断 pass，灰度开关）

新增 `stage1/typecheck.mud`：按 `spec/11-types.md` 做整程序约束推断（std 一起
分析）。类型节点表 + 变量约束/统一（occurs check 防递归类型）、重载运算符
延迟规则（`+` `at` `slice`）、`lmb` 箭头类型（参数/返回变量参与统一）、
record 结构类型、模块记录类型、`c_bind_*` 角色→类型 + 特殊原语表。**只推断
不拒绝**：失配只计数；`NBLANG_TYPES=1` 环境变量打开时在 stderr 打印摘要，默认
不执行、不改变编译行为。

自编译实测：26799 表达式 / 429 lambda / 473 函数类型节点，191 个（40%）函数
类型完全具体。推断一次约 +25 ms（会违反 ≤50% 护栏）；typecheck 源码本身
（+1000 行）把默认自编译从 0.176 s 抬到 0.217 s（同机 CPython 0.446 s，
**49%**）。下一步先靠 T3 条件优化腾时间余量，再接入默认流水线并开 T2b 诊断。
`tests/run.py --nblc` 140 passed；`compare.py` 0 差异；anchor 重封 + chain OK。

## v3.44 — T1：record 静态形状

按 `docs/types-plan.md` §2 落地：字段名/长度进入编译期静态 shape 描述符
（`NbShape { n, names, klens }`），对象只留 `{shape*, vals}`。新编译器发
`nb_rec_new_shape(&nbx_shd_K)` + `nb_rec_put`，不再逐字段 `nb_rec_key`（一次
自编译少 68 万次名字复制与 arena 分配）；`NbField` / `NbRec.hint` 删除，
`nb_field_c` 的每调用点缓存判定改为比较 shape 名字表。

- 兼容：`nb_rec_new(n)` + `nb_rec_key` 保留，建运行期 shape——冻结 stage0 与
  旧编译器产物仍可链新 runtime（`tests/run.py` 默认路径 136 passed + 2 skipped）；
- 产物：golden/`-ir` 快照更新（去 `rec_key` 行、加形状描述符）；
- 数据：自编译 0.183 → **0.176 s**（同机 CPython 0.450，51% → 39%）、峰值 RSS
  162 → **139 MB**；`spec/09` §1/§5.12/§5.13/§11 更新；anchor 种子重封，
  `anchor.py chain` 从种子自举通过，`compare.py` 4 项 0 差异。

## v3.43 — 类型语义修订（规范先行）

绑定与函数类型改了两条规则，新增 `11-types.md`，并给出实现路线
（`docs/types-plan.md`）。**实现状态：规范先行**——stage1 的推断/检查 pass
尚未落地，行为与旧版一致（运行期 panic 照旧）；测试不再依赖被禁止的写法。

### 改了什么

1. **`var` 是固定类型的可变绑定**，不是"变量无类型"：
   `var x = 1; x = "s"` 是类型错误（`00` §5、`01` §3.2）。
   `tests/cases/scopes.mud` 去掉"换类型"演示，改为同类型改值。
   只读位不变：给 `let` 赋值仍是运行期 panic `immutable: x`。
2. **`lmb` 绑定得到箭头类型** `(T₁, …, Tₙ) -> R`：参数类型由函数体内用法推断，
   返回类型由块尾值 / `return` 推断；`var f` 可换绑，但只能换到类型兼容的
   函数；动态位置来的未知函数值退到 `lmb` 兜底（`00` §6、`01` §2/§3.3、
   `11-types.md` §3）。
3. **新增 `11-types.md`**：类型集合（含并集与 `?`/`lmb` 兜底）、绑定与可变性、
   箭头类型推断、运算符/内建重载表（与 `01` §5–§7.3 语义一致）、`record`
   结构形状（无名义身份；动态键用 `map`）、`c_bind_*` 与角色的对应、静态
   错误与运行期 panic 的分界、与优化/内存回收的关系。
4. **静态错误 vs 运行期 panic**：静态已知的类型不符归编译错误；推断不出的
   保留运行期 panic。`01` §8 增列"类型错误"一条（随推断 pass 落地生效）。
5. **record 是结构形状**：字段名 → 类型有序表；字段集固定、无名义身份，
   与 `map`（动态键）职责分开（`guide`、`01` §2、`11` §5）。

### 实施路线（`docs/types-plan.md`）

- **T1**：record 静态形状（字段名搬到编译期 shape 描述符，对象只剩值数组）——
  不需要类型系统；估算一次自编译省约 23 MB（136.9 → ~114 MB）、字段访问
  去掉字符串比较；旧 `nb_rec_new/rec_key` API 保留以兼容冻结 stage0。
- **T2**：整程序约束推断 pass（std 一起分析）：先「只推断不拒绝」灰度跑全量，
  只给优化用；再开诊断（静态类型错误 → 编译错误；负例测试只对 `--nblc`）。
- **T3**：用推断结果去装箱、静态字段偏移、静态调用，并支撑逃逸分析/区域回收。

## v3.36 — 2026-12-14

帧优化（**只动产物形状，不动任何可观察语义**）。`09` §2.0 / §3 / §5 更新，
`runtime/nbrt.h` 与 `runtime/nbrt_data.c` 的私有契约跟着改。stage0 与 stage1
同步改动，两边产物仍然逐字节相同，fixpoint 仍然成立。

### 为什么

v3.35 的 `from_bytes` 之后实测一次自举（stage1 编译自己，1.45 s）：

| 采样热点 | 占比 |
|---|---|
| `nb_scope_new` | 31.4 % |
| `nb_str` | 11.6 % |
| `nb_field` | 11.3 % |
| `nbx_arena_alloc` | 9.6 % |
| `nb_slot_def` | 4.3 % |

计数器版本一致：**2200 万次建块、2900 万次建槽、3500 万次 `nb_str`
（其中 2900 万来自 `nb_slot_def`）、2.19 GB arena 分配、峰值 RSS 2.19 GB**。
也就是说编译器的运行时间大头花在"给不存在的名字分配内存"上。

### 四条改动

1. **没有绑定的块不建作用域**（占建块总数的 37 %）。`depth` 是编译期从作用域链
   尾数的，少压一层就自动少一层，不需要重映射。
2. **槽位名与冻结位改成编译期静态表**（`static const char *const nbx_nm_*[]` /
   `static const uint8_t nbx_fr_*[]`），`nb_slot_def` 删除。
3. **不逃逸的作用域放 C 栈上**（`NScope` + `NbVal[nbx_sl_*]`），逃逸的才进
   arena。逃逸判定是保守的：块体内出现过 `lmb` ⇒ 走 arena；槽位 > 64 也走 arena。
4. **字符串字面量静态化**（`static NbStr nbx_lit_*` + `nb_str_ref`），外加
   `nb_call` 从 `nbrt_data.c` 挪进 `nbrt.h` 内联（它原来跨编译单元，C 编译器
   永远没法摊平；每条动态调用都吃一次函数调用）。

record 字段访问另加了**每调用点下标缓存**（`nb_field_c` / `nb_set_field_c`）：
字段顺序建好就不变，同一处访问几乎总命中同一个下标。

### 数据（同一台机器，5 次取最优）

| 指标 | v3.35 | v3.36 |
|---|---|---|
| stage1 自举编译耗时 | 1458 ms | **467 ms** |
| 同输入 stage0（Python） | 627 ms | 678 ms |
| stage1 / stage0 | 2.3× 慢 | **1.45× 快** |
| 自举峰值 RSS | 2193 MB | **159 MB** |
| 空循环体（`i = i + 1`） | 20 ns/轮 | 2 ns/轮 |

### 顺带修掉的

- `nbrt.h` 的 `static inline` 全部标 `NBX_UNUSED`：clang 会对未使用的
  `static inline` 报 `-Wunused-function`，`-Werror` 下整个产物编不过
  （gcc 不报，所以这个 bug 只在 clang/Android/macOS 上红）。
- `tests/cases/bind_value_reread` 改用 `strtol` 造 `errno`：C 标准强制
  `ERANGE`/`EINVAL`，而 libm 置不置 `errno` 是实现自由（bionic 不置）。
- `bootstrap.py` 用 `copy2` + 补执行位：`copyfile` 在 Unix 上产出 0644，
  装完直接 `Permission denied`。
- 解析器加嵌套深度上限（200），stage0/stage1 两边同一常量、同一诊断
  （`nesting too deep`，退 1）；这里原来是 Python 抛 `RecursionError`、
  stage1 直接 SIGSEGV。

## v3.35 — 2026-12-13

新增原语 `from_bytes`，并把「构造字符串的成本」写成规范。**只有 `02` 变更。**

### 为什么

v3.34 落地后实测：`lower` 那 1.1 s 不是 `map` 的账（`map` 里都是小表），是 `string.format` / `join`：**10 万次 format 4.5 s**。

原因是构造路径的分配次数：`to_string(42)` 按 v3.13 的写法是"每位数 `character(d)` → 每位数一个 `NbStr` → 攒数组 → `join`"，一次 `format("{}:{}", [a,b])` 约 **14 次分配**。`join` 本身没问题（一次分配 + memcpy），贵的是凑它的输入。

### 新增 `from_bytes(arr, from, to) -> str`

`at(str, i) → int` 的逆运算：半开区间的字节拷进一个新 str，元素必须是 0..255 的 int。

有了它，"先写到可写数组、再一次成串"才可能——`arr` 本来就可用 `set_at` 写（v3.33 已内联），之前只差"数组 → str"这一步。

于是一次转换只要 **1 次分配**（结果本身），`format` 只要 **2 次**（目标缓冲区 + 结果），都与参数个数无关。

### `02` §3.3.1「构造字符串的成本模型」

两条硬要求：

1. 字符串函数的分配次数是 **O(1)，与输出长度无关**；允许的分配只有结果本身和复用的模块级 `arr` 缓冲。
2. **`join` 必须是 O(总字节数)**，一次分配 + 逐段 memcpy，不许退化成反复追加。

外加一条容易踩的：**每个用 scratch 的函数各用一个模块级缓冲**——`format` 会调用 `to_string`，共用一个数组就会互相覆盖。

### 对 stage0 的影响：零

新原语由 runtime 提供，编译器只把它当 `c_bind_func` 绑定的一个符号，**不认识它的语义**。所以冻结的 stage0 照样能编译新版 `std/core/string.mud`，产物文本两边一致，fixpoint 不受影响。

## v3.34 — 2026-12-13

`std/core/map` 从"线性查找"改成**必须均摊 O(1)**。**只有 `02` 内容变更。**

### 为什么

实测数据（同一份 stage1 源码）：

| 调用 | stage1 | stage0 |
|---|---|---|
| `-tokens` | 49 ms | 79 ms |
| `-ast` | 41 ms | 85 ms |
| `-c` | 478 ms | 278 ms |
| `-ir` | **1693 ms** | 385 ms |

词法与解析都不慢，**瓶颈全在 `lower`**：那一阶段多出 1215 ms，而 stage0 只多 107 ms。

算账：若 `lower` 里有一张几千条目的 `map`，线性查找每次一次字符串 `==`（约 20 ns），`n = 5000` 时 `n²/2 × 20ns ≈ 250ms`，`n = 10000` 时约 1 s——和观测到的量级对得上。前端不炸是因为符号表按块分，每张只有几十条。

这条原来是 `§3.2.2` 亲手写的："用线性查找而不是哈希：编译器规模的符号表够用。" 那句话在 `§4` 又撞上"编译器必须用 `map` 建符号表"的自我检验——两个规定合起来就是"编译器必须平方级变慢"。

### 改成什么

- `§3.2.2` 首句：**查找必须均摊 O(1)**，并明说线性查找不合格。实现方式不限（哈希桶 + 插入序键数组，或任何等效做法）。
- 删掉那个 `record[ keys, vals, size ]` 的形状示例——它是"线性 + 两个平行数组"的具体做法，写进规范等于把实现钉死，与"实现方式不限"矛盾。字段形状本来也不可观察（`keys` 会返回新数组）。
- 补一句：**插入序与哈希无关**，哈希只决定查找路径，不决定 `keys` 的顺序。
- `§4` 的自我检验补一句它的另一面：这个库的查找复杂度是**编译器性能的下界**，所以 O(1) 是硬要求，不是优化。

### 顺带撤回上一轮的建议

上次我建议把 `find` 恢复成原语、加字符集扫描——**上面的数据不支持**：stage1 的词法已经比 stage0 快。那条不做。

## v3.33 — 2026-12-13

stage1 已自举完成，针对「产物体积大、编译速度慢」放开四处。**内容变更：`01` `02` `04` `07` `09`。**

设计的硬约束：**默认模式下的产物文本一个字都不变**，所以已经成立的 fixpoint 不受影响。四条改动里只有 `--release` 会产生不同的 C，而它自带"不同模式不可比"的隔离。

### 1. `--release`：可以删掉插桩

`09` §6.1 新增两种构建模式：

| 模式 | 开关 | 插桩 |
|---|---|---|
| debug（默认） | 无 | 每条语句一行 `nb_set_here` |
| release | `nblc --release` | **完全不生成** |

release 下 `nb_here` 保持初值（`line == 0`），panic 自动落到 `01` §9.1 本来就写好的降级形式 `panic: <msg>`。**没有新增语义**，只是不去写那个位置。省掉的是每条语句 3 次 store。

`04` §8 加了这个选项并写明：不同模式的产物不可比，fixpoint 只在同一模式下比；`--release` 那条链路要单独验。`01` §9.1 也补了一句指向它。

### 2. `nbrt` 可以拆

`02` §3 加："物理组织不限——一个 `.o`、多个 `.o`、静态库，或 `nbrt.h` 里的 `static inline`，都可以。编译器只按符号名引用。"

`07` §1 相应补一句：`.libs` 里的 `-lnbrt` 是**逻辑名**，由外层脚本用任意组合满足，不随 runtime 的物理划分变化。

### 3. `static inline` 明确允许

`09` §8 的嵌入块从"声明块"改成"声明与内联定义块"，并列出适合内联的热路径符号（`nb_add` `nb_lt` `nb_eq` `nb_truth` `nb_at` `nb_field` `nb_slot_get` `nb_int` …）。

生成代码仍然只写符号名调用，**产物文本不变**，所以 fixpoint 安全；不内联时每次运算都要跨目标文件调一次。这是四条里性价比最高的一条，且不需要改任何生成逻辑。

### 4. `NbRec` 加 `hint`

`09` §1：

```c
typedef struct { int64_t n; NbField *f; int64_t hint; } NbRec;
```

`nb_field` / `nb_set_field` 先试 `f[hint]`，命中直接返回，否则线性扫并写回。明确规定它是**纯缓存**：`keys` 的插入序、字段匹配、错误行为一律不变；初值 0；不参与产物文本。

按名字线性扫字段是编译器里最高频的操作之一，一次命中省掉 4~6 次 `memcmp`。

### 顺带说明

`09` §6 原来的条目整理成 §6.2「其余规则」，内容未变。

## v3.32 — 2026-12-13

全量核对后的一次收口：4 条硬矛盾、7 条缺口、6 条措辞，全部落进 spec。**内容变更：`00` `01` `02` `03` `04` `07` `08` `09`。**

### A. 硬矛盾

**A1 `not` 的优先级**（`00` §2）。原表把 `not` 和一元 `-` `~` 并列在第 1 级，与同节标题"照 Python"矛盾。Python 里 `not` 在**比较之下、`and` 之上**。改成 11 级，`not` 独占第 9 级，并在 §2 与 §3 各加一句说明（`not a == b` 读作 `not (a == b)`）。

现有 `logic` 用例区分不出来（`not 2 in xs` 两种解析都得 0），要补一个 `not 1 == 2`（Python 得 1，旧表得 0）。

**A2 比较表**（`02` §3）。`<` 行原写"混合即错"，与 `01` §6/§7.3 的数值提升冲突。改成：同为 int / 同为 float / 同为 str，或 int-float 混搭按 §6 提升；其余 panic `cannot compare <type> and <type>`。`==` 行补一句"**非数值混搭返回 0，不 panic**"——这条原表漏了，S1 会理解成报错。

**A3 `c_bind_value` 与槽位模型**（`01` §3.1）。补"惰性绑定不占槽，每次求值重新读 C 符号"；并写明若它被 `export`，模块记录里存的是初始化时读到的那一个值（跨模块是快照）。这是可观察差异（读次数、读时机），必须写。

**A4 原语表的「角色」列口径**（`02` §3 + `01` §9.5）。三处打架：表里写具体角色、§3 末尾规定"一律 `value`"、§9.5 却拿表里的写法当期望类型文案。改成：

- 列名改为「参数类型 → 返回」，写语言层类型（`str | arr | rec → int`），并说明 `|` 表示接受任一、`value` 表示任意；
- 保留"绑定一律 `value`"的规则；
- `01` §9.5 改成"期望类型取该列左边，多个类型用英文列举 `<a>, <b> or <c>`"——`len` 就是 `want str, arr or rec`；
- `02` §4 的示例从 `[int, str]` / `[float]` 改成 `[value, value]` / `[value]`。

### B. 缺口

| 项 | 定案 |
|---|---|
| B1 浮点字面量越界 | **编译错误**（`float literal out of range`）。计算产生的 ±∞ / NaN 不受影响。`-ast` 因此不会遇到 `inf`，不用定它的写法 |
| B2 整数的调试写法 | `04` §5.1 补：十进制、负数带 `-`、十六进制归一。§5.3 的"与源码同形"改成"结构同形，字面量按 §5.1 归一" |
| B3 `.libs` 里 `nbrt` 的位置 | **第一行固定 `-lnbrt`**，其余按 `09` §8 |
| B4 判重键 | 写成可字符串实现的形式：入口键 = 命令行参数原样；模块键 = 搜索目录原样 + `/` + 模块名 + `.mud`。明确不许 `abspath` / `normcase` |
| B5 同名不同文件 | **编译错误 `duplicate module name: <名>`**；同名同文件才是同一模块 |
| B6 启动示例的未用变量 | 改成 `init_lexer();`，并说明模块记录由 `init_*` 自己赋值 |
| B7 `nb_exec` | 删掉这个不存在的符号，改成"运行期 panic 由 runtime 直接 `_Exit(2)`" |

### C. 措辞与交叉引用

| 位置 | 改动 |
|---|---|
| `03` §3 | 搜索顺序改成 `-I` 最前，与 `04` §8、`08` §1 一致 |
| `04` §1 | 文件表"用于报错与 `-deps` 显示"；判重在分配 `file_id` 之前用字符串键 |
| `01` §12 | 退出码 2 补齐三种：用法错误、编译器内部 panic、请求未实现的模式（`-S`） |
| `02` §3.1 | `read_line` 的那段从"实现需要缓冲"改成"行为是规范、实现自由（stage0 用逐字节读，无状态）" |
| `02` §3 | 补一句"本节按原语类别列，模块归属见分组表" |
| `09` §3 | `init_<模块>` → `init_<mangled>` |

## v3.31 — 2026-12-13

`v3.30` 引入的 `<mangled>` 规则自相矛盾：正文写 `_`→`_U`、`/`→`_S`，但同段的例子要求 `a_b` → `a_U_b`、`std/core/array` → `std_S_core_S_array`——只有**每个分隔自带尾随下划线**（`_U_` / `_S_`）才同时成立。实现已按例子落地，`static`/`names` 锁的就是这套，所以改正文而不是改例子。

`09` §3 的规则改为：

```
_  →  _U_     先做
/  →  _S_     后做
```

`a_b` → `a_U_b`、`std/core/array` → `std_S_core_S_array`。

`09` §9 的示例名跟着改：`init_std_S_core_S_array @std/core/array:1`（原写的 `init_std__core__array` 是 v3.30 之前的旧名）。

**记一笔待观察**：`_U_` / `_S_` 这套编码不是前缀码（`_` 本身也是合法字符），严格的唯一可解码性没有证明。真实模块名里撞车的概率可以忽略，但如果哪天需要确定性保证，换成按字节十六进制转义（`_`→`_5F`、`/`→`_2F`）就是显然单射的。现在不动，因为实现和测试已经锁在这套上。**内容变更：`09`。**

## v3.30 — 2026-12-13

四处不一致 + 入口名的两个边界。**内容变更：`01` `04` `08` `09`。**

### 四处不一致

| 位置 | 问题 | 改成 |
|---|---|---|
| `04` §5.1 | 例子写 `1e20 → 1.0000000000000000e+20`，与 `%.17g` 不符 | `%g` 去尾随零，实际是 `1e+20`。示例改正，并加一句说明 |
| `09` §9 | 示例还写 `@a.mud:12`，正文已改成模块名 | 改成 `@a:12`，并补 `init_std__core__array @std/core/array:1` 这个例子 |
| `01` §1 | 说"`main` 必须是 0 参数函数"，与 `08` §2.1 冲突 | 改成"以 0 个实参调用；需要实参是运行期 panic" |
| `09` §3 | `<mangled>` 只把 `/` 换成 `__`，`a/b` 与 `a__b` 会撞 | 改成单射：`_` → `_U` 先做，`/` → `_S` 后做 |

### 入口名的两个边界

**绝对路径泄漏**：`nblc D:/x/foo.mud` 会让模块名变成整条路径，写进产物就违反 `09` §10 第 2 条。

**非法 C 标识符**：文件名含 `-`、空格或以数字开头时，`nb_mod_*` 编不过。

一并解决：**入口模块名 = 清洗过的 basename**。

> 丢掉目录部分与 `.mud` 后缀 → 非 `[a-zA-Z0-9_]` 换成 `_` → 首字符是数字则前置 `_` → 为空则用 `entry`

`nblc dir/main.mud` → `main`；`nblc D:/x/foo-bar.mud` → `foo_bar`；`nblc ./2pass.mud` → `_2pass`。

`08` §1 的模块名字符集也跟着收紧：**每个段的首字符必须是字母或 `_`**，否则 `import("123")` 会产出 `nb_mod_123` 这种编不过的名字。

### 要重生成的东西

`<mangled>` 变了（`std/core/array` 从 `std__core__array` 变成 `std_S_core_S_array`），所以 C 产物、`-ir` 首行、`-deps` 里的模块名都要重新对一遍。

## v3.29 — 2026-12-13

S1 之前必须定死的六处，全部落地。**内容变更：`01` `02` `04` `07` `08` `09`。**

选这六条的标准：**机械翻译 stage0 时会各自发明出不同东西**——不定就等于让两份实现各写一套。

### 1. `std/core/map` 的行为（`02` §3.2.2）

原来只有七个名字。现在照 `std/core/map.mud` 的实际实现写死：`record[ keys, vals, size ]` 两个定长数组 + 线性查找；键只收 `str`；`put` 已存在只换值不换位；`get` 不存在给 `null`（与"存在但值为 null"不区分，要区分用 `has`）；`remove` 不存在无操作、其余键相对顺序不变；`keys` 返回按插入序的**新数组**。

这是最硬的一条：编译器的符号表、导出表、槽位表全靠它，`keys` 的顺序一飘，`09` §10 第 6 条就废。

### 2. 文件名一律是模块名（`04` §1）

文件表从 `file_id -> 路径` 改成 `file_id -> 模块名`，并规定：

- 入口模块名 = 命令行文件名去掉 `.mud`、反斜杠换 `/`（`nblc dir/main.mud` → `dir/main`）
- 其余 = `import` 里那个字符串
- **诊断、panic 位置、`-deps` 只显示模块名**，不显示绝对路径或 cwd 相对路径

这条顺手修掉一个现存 bug：cwd 相对路径会让同一份源码在不同目录下报出不同的 stderr，基线根本没法比。

### 3. 字面量转义与浮点写法（`04` §5.1）

`-tokens` / `-ast` / `-ir` 三种快照共用一个转义规则：`\"` `\\` `\n` `\t` `\0`，`0x20`…`0x7E` 原样，其余 `\xNN`（两位小写）。这条照 stage0 里已有的 `escape_bytes` 写，本来就该进规范。

### 4. `-ast` 的浮点：`%.17g` 且补 `.0`（`04` §5.1）

不实现最短往返。理由：那要复刻 Python repr 的指数切换阈值（`1e16`、`1e-5`），等于给一个调试格式写一个 Ryu 量级的东西；而语言层的 `to_string_float` 已经是 `%.17g`，再搞一套就是同一种格式化两种写法。

补 `.0` 是为了让 AST 里能区分 `1.0` 和 `1`。**这条只管调试输出**：`string.to_string_float` 与 C 产物里的浮点字面量仍是纯 `%.17g`，三处别混。

`tests/cli/*.ast` 里锁着 `0.0` / `1.0` / `-0.0025`，换规则后要重生成快照——趁 stage0 没冻结，现在改比以后（S1 阶段）改便宜。

### 5. 十六进制字面量同样受限（`01` §7.1）

`0xFFFFFFFFFFFFFFFF` 是编译错误。语言没有无符号类型，让十六进制写出负数等于引入"同一个值两种写法"。要全 1 位模式就写 `-1`。

### 6. `.libs` 与 `-deps` 的格式

- `.libs`：每行 `-l<名字>`，顺序按 `09` §8；**`-o` 缺省时不生成**，只在 stderr 提示第三方库（不含 `nbrt`）
- `-deps`：一行一模块、按初始化顺序，`<模块名>: <依赖1>, <依赖2>`，无依赖写 `-`

### 附：入口的元数

`08` §2.1 补一句：入口以 0 个实参调用，`main` 若需要实参是**运行期** panic `arity: want <N>, got 0`，不是编译错误（静态查不出一个值的元数）。

## v3.28 — 2026-12-13

两处冲突各自收口。**内容变更：`01` `02` `09`。**

### `record` 的三个键操作：明文豁免，保留 `str` 角色

`field` / `set_field` / `has_field` 不能改成 `value`：`09` §5.13 让 `p.x` 直接降级成 `nb_field(p, "x", 1)`，键是编译期常量、走 `(const char*, int64_t)`。用 `value` 会与 runtime 签名对不上。

三条路都否掉了，只留下豁免：

| 做法 | 否决理由 |
|---|---|
| 改 `09` §5.13，键以 `NbVal` 传 | 字段访问是最热操作，每次多造一个 str 值。为一句报错给热路径加开销 |
| 加专用符号（`nb_field_v`） | 同一操作两个符号、两份检查，只为措辞 |
| 保留 `str` + 豁免 | 只影响显式调 `record.field(p, k)` 的措辞；`p.x` 不经过绑定 |

代价是这三条消息带 `nb_` 前缀。它们已作为**第二处例外**登进 `01` §9.5（第一处是 `std/c`），所以这是规定，不是漏洞。`02` §3 和 `09` §5.13 各写了原因。

### 原语类型错的文案：一条通则收口

原来只登记了 `grow` 一条，其余（`filled` / `join` / `close` / `panic` / `parse_float` …）没进表。现在 `01` §9.5 加一条**通用行**：

```
<原语名>: want <期望类型>, got <type>
```

期望类型的写法取自 `02` §3 各条目的「角色」列——`want int`、`want str or arr`、`want str, arr or rec`。这样不必为每个原语重复一行，格式只有一处定义。

配合 v3.27 的"原语参数角色一律写 `value`"，这条通则覆盖全部原语：检查在 runtime 内部做，`<who>` 是语言层短名。

## v3.27 — 2026-12-13

`array.grow` 的 panic 文案定下来，顺带堵掉同一类洞。**内容变更：`01` `02` `07`。**

### 定下的三条

| 场合 | 文本 |
|---|---|
| 参数类型 | `grow: want arr, got <type>` / `grow: want int, got <type>` |
| 缩容 | `grow: cannot shrink <len> to <n>` |

已进 `01` §9.5。

### 同一类洞：原语绑定用了具体角色

现在 `std/core` 里 `filled` `grow` `join` `character` `parse_float` `to_string_float` `panic` 的绑定用了 `int` / `str` / `float` 角色，类型检查因此落在 glue 里，而 glue 只知道自己手里的**符号字符串**——报出来是 `nb_arr_grow: want int, got str`。`nb_arr_grow` 是用户从没见过的名字。

新规则（`02` §3）：

> **原语的参数角色一律写 `value`，类型检查做在 runtime 内部。** `std/c` 不适用——那里绑的是别人的 C 函数，具体角色是唯一手段，`<who>` 就是符号串。

于是：

- `01` §9.5 补一句"消息里的名字一律是语言层的"，并且 `std/c` 是唯一例外。
- `07` §8.1 明确 `nb_arg_*` 的 `<who>` 由 glue 填 `c_bind_func` 的符号实参。
- 实现侧要做的：把那七个绑定的角色改成 `value`，把对应的 tag 检查补进 runtime（`grow` 的 int 检查从 glue 挪进 `nb_arr_grow`）。改完那七条消息里就不会再有 `nb_` 前缀。

## v3.26 — 2026-12-13

`guide.md` 跟到 v3.25。**只有活文档变更，冻结文件无改动（仍为 v3.25）。**

- **§2** 补三种赋值目标的例子，并把 `f().x = 1` 不合法这条写进去。
- **§5** 补 `array.grow`（含"实现会原地延长"这句，否则读者会以为它总是复制）、`vec.reserve`、`vec.to_array`，以及 vec 分块布局的一句话解释。
- **§5** 加一条"别去读 `v.blocks` / `v.size`"——名字写在规范里是为了 `keys` 的一致性，不是让人当 API。
- **§11** 补两条库层消息（`vec: index out of range`、`vec: pop from empty`）与"库层 panic 一律 `<模块名>: <说明>`"的规则。
- **§13** 补两行。

## v3.25 — 2026-12-13

定下库层 panic 文案的归属：**不搬进 `01` §9.5 那张表，改为在表下加一段约定 + 一张索引。** 只有 `01` 内容变更。

理由：`01` §9.5 那张表的每一条都来自 runtime，测试一跑就能对上；库层消息来自 `.mud` 代码，跟着模块自己演进，塞进同一张表会让"这条归谁维护"变模糊。之前的教训是重复的表必然两边过期（`02` §1 的角色表就是这么废掉的）。

现在的规定：

- 库层文案一律 `<模块名>: <小写说明>`，不以句号结尾。
- 登记在**该模块自己的规范条目**里（`vec` 的两条在 `02` §3.2.1）。
- `01` §9.5 只放一张索引表指向出处，不重复文本。
- 加一条库层消息 = 改规范，条目和测试一起改。

## v3.24 — 2026-12-13

把 vec 扩容的垃圾问题按 A / B / C 三个方案一起写进规范。**内容变更：`00` `01` `02` `04` `09`。**

基线：`vec` 指数扩容时旧缓冲区留在 arena 里永不回收，翻倍序列的总分配量约为终值的 4 倍（10 万 token 占 6.4 MB）。

### A. `array.grow(a, n)` —— 新增原语

```
grow(a, n) -> 长度 n 的新数组：前 len(a) 个元素照抄，其余为 null
```

- **语义是纯函数**，原数组不变（`len` 不变、元素仍按原长度可见）。
- **实现可以原地延长**：当 `a` 的元素区正好在 arena 顶端时，把指针往上顶即可，连复制都省掉。偷懒失败就退回复制——**最坏等于今天，不会更差**。
- 观察不到偷懒：旧数组的长度锁住了它能看到的那段。
- `n < len(a)` → panic。

符号 `nb_arr_grow`，进 `02` §3 数据表与 §3.1 分组（`std/core/array`），也进 `09` §11 的数据行。

### B. `std/core/vec` 改分块布局

新增 `02` §3.2.1，**把 vec 记录的字段集写进规范**——因为 `keys(v)` 和直接字段访问是可观察的，两份实现形状不同就对不上。

```nblang
record[ blocks: [], size: 0 ]      ;; 元素 i 在 blocks[i / 32][i % 32]
```

`blocks` 是指针数组，块大小固定 32，`blocks` 长度是高水位（`pop` 不缩回）。

四条硬规定：越界必须自己查（`vec: index out of range`，不能指望 `array.at`——块内越界处是 `null`，会静默返回值）、`pop` 空 panic `vec: pop from empty`、`push` 只在跨块时追加、`reserve` 保证后续 n 次 push 不分配。

效果：复制的是块指针而不是元素，同样的增长只留约 12% 垃圾；配合 A，顺序 push 时接近零，交替 push 时也不会退化。

### C. `vec.reserve(v, n)`

`std/core/vec` 的导出加一个，知道规模的场景（读文件、已知长度的解析）直接要够。

### 顺带修掉一条真矛盾

`04` §2.2 的 `Assign` 写的是 `name: Sym`，按它 `p.x = 5` 都不合法——但 `guide` §5 明确说 `a[1] = 99` 合法，`02`/`09` 也都按"下标赋值存在"写的。这是硬冲突。

改成：

- `00` §3 加 `assign` 产生式，目标限 `SYMBOL ( '.' SYMBOL | '[' expr ']' )+`，**不得以调用结尾**（`f().x = 1` 非法）。
- `04` §2.2 的 `Assign` 改成 `target: Sym | Field | Index`。
- `01` §3.2 把三种目标的检查分别写明：名字查只读位、字段等价 `set_field`、下标等价 `set_at`。
- `09` §5.3 注明非名字目标走 §5.13 的 `nb_set_field` / `nb_set_at`。

## v3.23 — 2026-12-13

`guide.md` 跟到 v3.22。**本次只有活文档变更，冻结文件无改动（仍为 v3.22）。**

- **§10 重写**：原来只有一张七行的角色表，且 `value` 和 `handle!` 的说明是错的（`handle!` 是返回角色，不是参数角色）。现在分四节：参数角色、返回角色、结构体怎么办、几条规矩。
- **§10 新增「结构体怎么办」**：`c_bind_field` / `_set` / `c_bind_alloc` / `c_bind_deref` 的用法，`cstr` 与 `int_ptr` 各一例，附 `localtime` 静态区与 `mktime` 写回两个坑。
- **§7 新增「取一个字节」**：语言没有"字符"这一级，`s[i]` 给 int 不是 str，`slice` 半开区间，`s[0] == "a"` 恒为 0。
- **§11 panic 表**补 `slice: out of range` / `null handle` / `null str`。
- **§13 别这么写**补三行：`s[0] == "a"`、绑路径用 `str` 而不是 `cstr`、手写 C 包装函数。

## v3.22 — 2026-12-13

补两个参数角色，修掉"只收单个 `const char*` 的 C 函数无法绑定"这个洞，另修四处内部不一致。**内容变更：`01` `02` `07` `10`。**

### 新增 `cstr` 与 `out_buf`（来自 `strftime` / `stat` 的实测）

`strftime` 的 C 原型是 `size_t strftime(char *s, size_t max, const char *format, const struct tm *tm)`，4 个实参；而 `[out_bytes, str, handle]` 会展开成 5 个——`out_bytes` 变成 `(char*, size_t*)`、`str` 变成 `(const char*, size_t)`，两个都不对。同一个根因让 `stat(path, &st)` 也不可绑。

| 新角色 | C 侧 | 用于 |
|---|---|---|
| `cstr` | `const char*` | 只认 NUL 的 API：路径、格式串、`fopen` |
| `out_buf` | `char*, size_t` | 容量是**值**、长度靠**返回值**报的 API：`strftime`、`snprintf` |

`str`/`cstr` 的分界是"要不要顺带长度"；`out_bytes`/`out_buf` 的分界是"容量走指针还是走值"。选错角色，`cc` 报 `too many arguments`，编译期就暴露。

`bytes` 返回角色的长度来源因此变成两条：有 `out_bytes` 取它写回的 `size_t`，只有 `out_buf` 取 C 返回值（<0 当 0，>容量按容量截断）。两者都没有是绑定期编译错误。

`10` 的 `strftime` 加回来了，角色写 `[out_buf, cstr, handle]`。

### 修掉的四处不一致

| 位置 | 问题 | 处理 |
|---|---|---|
| `07` §8.1 | 说 `nb_arg_handle` 遇 `null` 就 panic，与 §2"`null` 传 `NULL`"冲突 | 改为：`null` 给内部指针为 `NULL` 的 handle，不 panic；**已关闭**才 panic `closed handle` |
| `02` §1 | 角色表还是旧写法（`(int)` 断言 `NbVal`、`(status)` 返回 `long`） | **整张表删掉**，只留摘要与指向 `07` §2/§3 的引用。重复过一次，结果是两边都过期 |
| `01` §9.5 | 漏了 `index out of range` 与 `slice: out of range`（有用例锁着） | 补两行 |
| `02` §4、`07` §7 | `std/core` 示例写着 `c_header "nbrt.h"` | 删掉。声明块无条件嵌入，写它只会额外要求 `cc -I runtime` |

## v3.21 — 2026-12-13

撤掉"`c_bind_*` 只能在绑定模块里用"的限制。**内容变更：`07` `09`，`03` 的注释随之改。**

### 为什么删

那条限制**没法实现**：编译器凭什么判断一个模块算不算"绑定模块"？只能靠路径约定（`std/c/` 下的才算），而那就是"名字→语义"的暗规则，与全项目原则冲突。代码里也没有任何地方需要它——`c_bind_*` 就是普通调用表达式。

现在的规则：

- `c_header` / `c_link`：**顶层语句**，与其他顶层指令一样在扫描期消费。
- `c_bind_*`：**普通表达式**，任何模块、任何位置都能写。

把 FFI 收在单独模块里仍然推荐（`std/c` 就这么做），但那是组织约定，不是语言规则。`03` 里那句"唯一用 `c_header` / `c_link` 的地方"已改成"例：FFI 绑定（不是语言要求这么做，只是好找）"。

### 补两条确定性规则

放宽之后有两个顺序问题会冒出来，原先只在 `std/c` 一处时看不出来：

- **`#include` 与 `.libs` 的并集顺序**：按模块初始化顺序（`09` §7）遍历，模块内按源码出现顺序，去重保留首次。写进 `09` §8 的表格。
- **`<idx>` 的编号依据**：从"出现顺序"改成"**源码位置（行、列）升序**"。理由：写在 `lmb` 函数体里的绑定，降级时机与写出位置不一致；按位置排才与实现策略无关。

这两个都是 `09` §10 逐字节比对的必要条件，放宽限制之后才成为必须。

## v3.20 — 2026-12-13

把 C 绑定做完整：**编译器永远不需要知道 C 的布局，只把类型名与字段名原样拼进表达式，让 `cc` 算偏移。** 这条一通，聚合类型就全都解了。

### `07` 新增五个绑定形式

| 形式 | 求值为 |
|---|---|
| `c_bind_field(T, f, role)` | `handle → 值`，读字段 |
| `c_bind_field_set(T, f, role)` | `(handle, 值) → null`，写字段 |
| `c_bind_deref(T, role)` | `handle → 值`，读 `*(T*)p` |
| `c_bind_deref_set(T, role)` | `(handle, 值) → null`，写 |
| `c_bind_alloc(T)` | `→ handle`，arena 里分配 `sizeof(T)` 并清零 |

绑定形式从四种变成九种（含 `c_header` / `c_link`）。生成形状固定写在 `§8.2`，`<idx>` 计数器覆盖全部六种 `c_bind_*`，`c_bind_value` 仍用 `nb_v_<sanitized>` 且不占号。

### `07 §2` 新增角色 `int_ptr` / `float_ptr`

把一个标量放进 arena 再把地址交给 C，用来传 `const time_t*` 这类只读指针。**只有只读语义**：C 若要写回，必须显式 `c_bind_alloc` 一块内存并用 `c_bind_deref` 读——"借出去的临时量"和"我持有的对象"必须能分辨。

### `07 §4.1` 新增：指针、结构体与内存

- C 的类型谱系在语言侧只有两个落点：**标量**与**不透明指针**（`handle`）。`time_t` / `size_t` / `off_t` 一律 `int`，任何 `T*` 一律 `handle`。
- 为什么不给编译器布局知识：生成的只是 `((struct tm *)h->p)->tm_year`，偏移由 `cc` 算。换平台、结构体加字段，`.mud` 一个字不用改；拼错类型名的后果是 `cc` 编译期报错，不是运行期崩溃。

### `07 §9` 补三行"不做"

`union` 与位域、布局描述语言 / `offsetof` 表、宽度校验（字段是 `int32` 而语言给 64 位值时静默截断，与 C 一致）。`结构体按值` 的原因也改成"只能通过 `handle` 间接操作"。

### `07 §8.1` 新增两个 helper

`nb_handle_from(void*)`（裸指针 → handle，不查 NULL，`c_bind_alloc` 用）与 `nb_arena_zero(int64_t)`（分配并清零）。

### `10` 的 `std/c/time` 从"只绑标量"变成完整绑定

`time` / `clock` / `difftime` / `mktime` / `localtime` / `gmtime` / `strftime` + `struct tm` 的九个字段读写 + `tm_alloc`。

原来那段"不绑 `time()` / `localtime()`，属于语法级改动"的结论**撤掉**：那不是语法问题（`c_bind_*` 都是普通调用表达式，`00 §3` 一个字不用动），是缺绑定形式和角色，现在补齐了。

另外记两条使用上的坑，都在 `10` 里：`localtime` 返回的指针指向 libc 静态区，下一次调用会被覆盖；`mktime` 会写回它收到的 `struct tm`，所以必须配 `tm_alloc`。

## v3.19 — 2026-12-13

新增 `std/c/time`（`clock` / `difftime` / `clocks_per_sec`）。**内容变更：`10`。**

`time()` / `localtime()` / `strftime()` 不绑：它们需要一个可写指针（`time_t*`）或 `struct tm*`，而参数角色是封闭集合（`07` §2、§9）。要壁钟时间，得先给角色加 `out_int`（或结构体描述）——那是语法级改动，不是加绑定能解决的。

## v3.18 — 2026-12-11

`07 §4` 补两条：为什么规范写 `int64_t` 而不是 `long long`，以及实现里确需 `long long` 时的约束。**只有 `07` 内容变更。**

## v3.17 — 2026-12-11

FFI 一节整体对齐实际实现。**内容变更：`01` `02` `07` `08` `09`，新增 `10`；`00` `04` 无内容变更，随集合记 v3.17。**

### `07 §3` 的返回角色表是错的，已重写

原表写"`int` `float` `str` 返回 `NbVal` 并断言类型"，与 `§4`"语言 `int` ↔ C `long`"直接矛盾，也让 `§7` 的 `sqrt`、`zlib` 示例无法成立。改成：**返回侧同样是标量转换**，只有 `value` 走 `NbVal` 通道。

`bad return type` 随之作废。新增 `null str`（`str` 角色遇 `NULL`）。

由此 `crc32` 的角色定案为 **`int`**：它返回 `uLong`，用 `value` 会按 16 字节 `NbVal` 解读 8 字节整数，行为未定义。`02` / `07` / `08` / `guide` 四处示例已改。

### `int` ↔ `int64_t`，不是 `long`

Windows 上 `long` 是 32 位，语言 `int` 是 64 位，宽度不对会静默截断。`07 §4` 改 `int64_t`。**runtime 的 `nb_arg_int` 目前返回 `long`，要跟着改。**

### `07 §8` 改成实际形状

每个 `c_bind_func` 生成**两个**函数：`nb_c_<mangled>_g<idx>`（角色转换 + 调 C）与 `nb_wrap_<mangled>_g<idx>`（套 `(NScope*, NbVal*, int64_t)` 闭包 ABI）。必须两个——`nb_call` 只认这一种 ABI，而 C 符号的实参是散开的。

- `<idx>` = 模块内 `c_bind_func` 的出现顺序；两个名字共用。
- `c_bind_value` 生成 `nb_v_<sanitized>`，非 `[A-Za-z0-9_]` 换成 `_`。
- 名字规则属于产物确定性的一部分（`09` §10 的逐字节比对靠它）。

新增 `§8.1` 列出 glue 可用的 12 个辅助符号及其用途；`09 §11` 同步收录。

### 新增 `07 §5.1` 关闭类符号表

`close fclose pclose closedir free munmap destroy release` —— 命中就把 handle 内部指针置空。这是全项目唯一一处"按符号名决定语义"，与"没有名字→语义的表"冲突，**登记为已知债务**（还款方向：给参数角色加显式标记，不是扩这张表）。

### 新增 `01 §9.5` panic 文本表

`00` §9 说消息文本算规范，但之前只有零散几句。现在把用户可见的全部格式化消息列成一张表（`arity:` / `<op>: want int, got …` / `no such field:` / `null handle` / `closed handle` …），并声明编译器内部不变量（`slot: index out of range` 之类）不在契约内。原 `9.4 SIGPIPE` 顺延为 `9.6`。

### `c_link "nbrt"` 删除

runtime 符号不是 C 库，`std/core` 的绑定模块不写 `c_link`，编译器无条件链接并按 `07` §1 写 `.libs`。原 `02 §4` 与 `07 §7` 的示例里写着 `c_link "nbrt"`，会让人以为 runtime 是可选项。

### 新增 `10-std-c.md`

`math` `ctype` `stdio` `stdlib` `zlib` 五个模块的导出名与角色，照实际实现写全。定位：**是规范的一部分**（FFI 用例要进三方差分），但不在 `02` §3.1 的验收清单里——那张管 `std/core`。

## v3.16 — 2026-12-11

`09 §8` 的括注过时：抽出 runtime 之后，声明文本在 `runtime/nbrt.h`，`runtime_h.py` 只负责读取。改成"读 `runtime/nbrt.h`，逐字节拷进产物"，并把"声明只有一处真相"这句话具体化到那个文件。**本次只有 `09` 内容变更，其余冻结文件仍为 v3.15。**

## v3.15 — 2026-12-11

按 stage0 实现的反馈（91 用例通过）修规范里六处写错的地方，外加 `format` 的接口决定。**改动只落在 `02` / `08` / `09`，其余冻结文件内容未变；集合版本统一为 v3.15。**

### `format` 改成数组形式（接口变更）

`02 §3.3` 要求 `format` 用 nblang 写，但 `00 §3` 的 `lmb` 形参只有 `(let|var) SYMBOL`，语言没有变参——**v3.13 那条要求是写不出来的**。

选定方案：**`format(tpl, args)`，第二个实参是数组**。

```nblang
string.format("{}: want {} got {}", [what, want, got])
```

没选"给 `lmb` 加 `rest` 形参"，因为 `rest` 在 `07` 里只是 FFI 角色，为 `format` 一个函数引入语法特性违反"不为实现方便加能力"；也没选"退回 runtime 原语"，那会让 `format` 成为 `std` 里唯一的变参特例。

`maybe` 之类以后要变参的库函数，同样用数组。

### `09` 的六处修正

| 位置 | 错在哪 | 改成 |
|---|---|---|
| §5.3 | 模板写 `nb_slot_set(cur, idx, v)`，没有 depth，取不到外层捕获变量 | 所有 slot 读写带 `(from, depth, idx)`；并给出三个 slot 符号的完整签名 |
| §5.3 | `nb_slot_def` 画在 `let` 那一句，与 §2.1"块内绑定名先收集"矛盾 | def 一律在**块入口**一次性发出，顺序 = 源码顺序；`let` 处只做 `slot_set` |
| §5 全节 | 模板里的 `t0/t1/t2` 是随手写的示意，被当成编号规则 | §5 开头加一条：模板里的编号只是示意，编号规则只有 §4 一条 |
| §5.7 / §5.8 | `t = nb_null()` 放在循环出口，`break` 跳过去就漏初始化 | `t = nb_null()` 移到循环**之前**；`break` 标签单独放在出口之后 |
| §6 | `static NbHere nb_here;` 写进生成的 C，与 runtime 独立编译成 `nbrt.o` 冲突 | `nb_here` 定义在 runtime；生成代码只 `extern`，赋值走 `nb_set_here(f, l, c)` |
| §8 | "runtime 原型"说得含糊 | 明确：生成 C 的顶部**原样嵌入**一份 runtime 声明块，不手写原型 |

### `02` 的两处补齐

- 分组表补 `std/core/record`（`field` `set_field` `has_field` `keys`，薄绑定）。之前这几个函数在 `02` 里没有归属模块。
- `§3.0` 补一条：**"唯一"约束的是导出**。运行时原语可以由多个 `std` 模块在内部私有再绑一次——否则 `string` 要用 `panic` 就得 import `io`，而 `io` 要 import `string` 来 `format`，直接成环。

### 其他

`08` §8 的 `io` 示例、`guide` §7 的 `format` 用法跟到数组形式；`03` 的测试示例里 `panic(...)` / `format(...)` 的裸调用一并修正。

## v3.14 — 2026-12-11

用户质疑"这语言是 Lisp 骨架吗"与"guide 是不是写偏了"。查下来只有一处是真错误，其余是我的越界。

### 真错误（已修）

`guide` §6、§12 里 `type_of(v)` 是裸调用。按 v3.12 起"原语不是全局名字"的规则，它会直接报 `unbound: type_of`。改为 `ty.type_of(v)` 并加 `import("std/core/type")`。

### 我上一版引入的重复（已删）

v3.13 我新加的 `02` §3.3 表里有一行让 `std/core/string` 转发 `len`，与 `std/core/array` 的 `len` 重复。这是我自己引入的，删掉后回到 v3.12 的实际状态：**`len` 只有 `std/core/array` 一个来源**。

### 越界的改动（已撤回）

`guide` §9 的示例模块被我改名 `vec` → `stack`，理由是"与 `std/core/vec` 撞名、读者会误会"。这不是错误：`lib/vec.mud` 与 `std/core/vec` 是两个不同的模块名，没有冲突；那只是口味。**已原样改回 `vec`**。

记一条给自己：冻结文件与活文档都只改事实错误，不改口味；冻结文件要改，先列出来等确认。

## v3.13 — 2026-12-11

S1 开工前的最后一块拼图：**`09-lowering.md` 新增**，外加把能写进 nblang 的东西从 runtime 里搬走。

### 新增 `09-lowering.md`（降级规范）

fixpoint 要的是"C 文本逐字节相同"，所以降级的每一步必须是唯一解。这份文件写死了：

- **值的表示**：`NbVal` 16 字节、8 个 tag、堆对象布局、`tag = -1` 表示未初始化槽位。
- **帧与作用域**：每块一个 `NScope`，arena 分配；`parent` 链把局部块与捕获块串成同一条链，所以**取槽位只有一条规则**——从 `cur` 沿 `parent` 走 `depth` 步。
- **临时变量与标签**：后序遍历分配 `t0, t1, …`，函数内全局递增不回收；原子节点不分配。
- **每个构造的降级模板**：块、`if`、`while`、`for`、`match`、`lmb`、调用、`record`/`arr`、索引/成员、短路。
- **panic 插桩**：每条语句一行 `nb_here.file = …`，表达式内部不插。
- **启动序列**：DFS 后序初始化，`import` 降级为全局记录引用，写 stdout 不缓冲。
- **C 文本格式**：4 空格、`\n`、不折行、声明集中在函数口、**产物里不许出现版本号/时间戳/绝对路径**。
- **确定性检查单 8 条**，其中第 6 条（容器遍历必须是插入序）是最容易踩的。

### 名字解析改到编译期（改语义）

`01` §3.1 原来写"运行期按名字查找"，允许实现优化。现在**定为编译期解析**：

- `Sym` 解析成 `(层数, 槽位号)`，运行期没有名字查找。
- **`unbound: x` 变成编译错误**（退 1），不再是运行期 panic。
- 代价：一个块内的绑定名必须先全部收集，所以同块内引用后面才声明的名字给 `uninitialized: x`（运行期 panic），不是 `unbound`。跨块不受影响。

理由：运行期查名字要维护"名字 → 槽"的表，还要每次走链；编译期算好是零开销，拼错名字也能当场报。

### 功能继续往 nblang 里搬（`02` 原语收缩）

| 从 runtime 删除 | 改由 nblang 实现 | 依赖的原语 |
|---|---|---|
| `nb_format` | `format` | `find` `slice` `join` `to_string` |
| `nb_find` | `find` | `len` `at` |
| `nb_split` | `split` | `find` `slice` |
| `nb_parse_int` | `parse_int` | `len` `at` |
| `nb_char_code` | `character_code` | `at` |
| `nb_to_string` | `to_string`（int 分支走十进制循环，float 分支转 `to_string_float`） | `type_of` `character` `join` `to_string_float` |

新增 `nb_to_string_float`（只做 `%.17g`）。`join` 保留原语，且**语义收紧**：元素必须都是 str，不再隐式 `to_string`——那是 `format` 的活。

新增 `02` §3.3，把上面每个函数"边界行为照抄哪一节"写明，实现时不需要自己发明。

### 修掉的矛盾

| 矛盾 | 处理 |
|---|---|
| `02` §比较 写 `==` "永不 panic，引用类型按同一性" | 与 `01` §6 冲突。改为：`==`/`!=` 对引用类型 panic `use is`，`is`/`is not` 对值类型 panic |
| `parse_integer`（原语表）vs `parse_int`（分组表、`guide`） | 统一 `parse_int` |
| `09` 初稿写 match 的 float "位相等" | 与 `01` §4.3"NaN 永不命中"冲突。改为 IEEE 相等，所以 `-0.0` 匹配 `0.0` |
| `04` §3 的管道里没有降级阶段 | 加 `lower` / `emit_c` 两级，并写明分界 |
| `04` §8 说 `-ir` "到 S3 再定" | 改为按 `09` §9 定义，现在就可用 |

### 版本

八份冻结文件与新增的 `09` 一并记为 **v3.13**。`03` `05` `06` `guide` 仍是活文档。

## 重建说明（v3.12 及以前）

**这份历史在 2026-12-11 被一次工具误操作整篇覆盖掉了**（写新条目时用了整篇写入而不是追加），git 里只有一个提交、提交的也是被截断的版本，无法恢复原文。

下面是按工程记录能确信的演进节点，**不附版本号与日期**——原编号已经找不回来，编一套新的比留白更糟。完整措辞见各处 `spec` 正文与对话记录。

| 阶段 | 已确立的事 |
|---|---|
| 最初 | 语言名 nblang、扩展名 `.mud`、编译器名 `nblc` |
| S-表达式时期 | 曾是 `(say 42)` 前缀调用，有 `define` / `set` / `function`，FFI 声明统一用 `c_function` |
| 去掉前缀语法 | 改为中缀运算符 + 固定括号角色：`{}` 恒为块、`[]` 恒为数据、`()` 恒为调用与分组；优先级照 Python |
| 一切皆表达式 | 块、`if`、`while`、`for`、`match`、`lmb`、`record`、数组、调用都有值；尾表达式带不带 `;` 决定它是值还是垃圾 |
| 绑定收敛 | 引入名字只剩 `let`（只读）与 `var`（可写）；参数、`for` 变量都必须带模式；`match` 模式不引入名字 |
| 函数收敛 | `lmb` 是唯一写法，删掉 `func` 与 `let f(x) =`；闭包捕获引用，槽位先建后求值，递归与相互递归天然成立 |
| 值模型 | 七种值，`NbVal` 16 字节；`arr` 定长，`push`/`pop` 从原语删除（那是 `std::vector`，C 没有） |
| 库/原语分界 | 判定标准"`C` 有就内建，C 没有就做库"；`vec` / `map` 是库，编译器自己的符号表必须用 `std/core/map` |
| 模块 | 模块 = 文件，模块的值是"导出名 → 值"的记录，跨模块调用就是取字段；`import` 只许在顶层 `let` 右侧、只收字符串字面量；入口 = 可达模块中唯一导出 `main` 的那个 |
| 无名字表 | 语言里没有"名字 → 语义"的表；标准库名字同样由模块导出，没有全局函数名 |
| 目标收窄 | 只做 x86-64，删除 Raspberry Pi 4 / 裸机路线 |
| 诊断 | panic 带 `文件:行:列`，退出码 2；编译错误退 1；错误消息文本算规范的一部分 |
| 冻结 | `00`–`08` 冻结，`03` / `05` / `06` / `guide` 为活文档；随后新增 `09` 降级规范 |