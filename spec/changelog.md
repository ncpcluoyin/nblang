## generics: specialize function values in returned literal record/array

- return statement with record/array literal propagates function return structure to generic function values;
- regression generic_return_literal_callback; v4 332, tests/run 140, check_static 708, bootstrap fixpoint.

## generics: specialize function values in assigned literal record/array

- assignment to typed variable with record/array literal propagates target structure to generic function values;
- regression generic_assign_literal_callback; v4 331, tests/run 140, check_static 708, bootstrap fixpoint.

## generics: specialize function values in record/array literal returns

- lambda tail record/array literal propagates expected return container struct to generic function values;
- regression generic_tail_literal_callback; v4 330, tests/run 140, check_static 708, bootstrap fixpoint.

## generics: specialize generic function values in literal call arguments

- call arguments that are record/array literals propagate expected field/element fn types to generic function values;
- shared __prop_lit_gv helper; regression generic_call_literal_callbacks; v4 329, tests/run 140, check_static 708, bootstrap fixpoint.

## generics: specialize generic function values in record/array literals

- typed record/array literal fields/elements instantiate generic function symbols against expected fn types;
- fix stack_rec field loop bound to vec.len;
- regression generic_literal_callbacks; v4 328, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: specialize generic function values assigned to typed record fields

- record field assignment instantiates generic function against field fn type;
- regression generic_field_assign_callback; v4 327, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: specialize generic function values in return statements

- typed return of generic function symbol/field instantiates against current function return type;
- regression generic_return_stmt_callback; v4 326, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: specialize generic function values in assignments

- assignment to typed fn variable instantiates generic function symbol/field against target type;
- regression generic_assign_callback; v4 325, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: specialize generic function values returned as tail expressions

- typed lambda tail expression of generic function symbol/field specializes against return fn type;
- regression generic_tail_callback_return; v4 324, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: typed local bindings specialize generic function values

- let/var fn-typed bindings instantiate generic function symbols/fields and record value specialization;
- lower skips direct base alias propagation for value-specialized bindings;
- regression generic_typed_callback_binding; v4 323, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: cross-module generic function callbacks

- module field generic function values specialize against expected fn types and rebind closures;
- regression generic_module_callback; v4 322, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: generic callbacks through generic higher-order functions

- specialized generic-value instance type replaces raw generic symbol type during call arg unification;
- regression generic_function_value_generic_callback; v4 321, tests/run 140, bootstrap fixpoint.

## generics: specialize generic function values passed as callbacks

- typechecker instantiates generic function symbol args against expected fn types;
- lower rebinds closure to the specialized function with original captured env;
- regression generic_function_value_specialize; v4 320, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: local method aliases participate in UFCS sugar

- parser UFCS pre-scan includes nested let/var names; local generic method aliases dispatch via UFCS;
- regression generic_local_method_alias; v4 319, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: propagate specialization tables through function aliases

- let aliases of local/module generic functions copy fn_specs; chained aliases work;
- regression generic_function_alias; v4 318, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: specialize explicit-generic functions with unannotated parameters

- generic calls with unannotated params register under g: keys and specialize by type args;
- regression generic_unannotated_param_explicit; v4 317, tests/run 140, bootstrap fixpoint.

## typecheck: deduplicate hard diagnostics

- hard/plain errors keyed by final diagnostic line in a per-analyze seen set;
- v4 316, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: validate outer generic bounds when instantiating generic type declarations

- generic type declaration bounds check actual generic type-var declared masks as subsets;
- regression bad_generic_type_bound_propagation; v4 316, tests/run 140, bootstrap fixpoint.

## generics: unify specialization keys on type arguments

- explicit generic functions with observed type args generate only type-arg-keyed specs;
- parameter-domain fallback retained when no type-arg observation exists;
- v4 315, tests/run 140, check_static 707, bootstrap fixpoint.

## generics: diagnose fail-to-infer generic type args at call site

- unresolved generic call type variables report at the call location;
- regression bad_generic_infer_ambiguous; v4 315, tests/run 140, bootstrap fixpoint.

## generics: recursively validate enum/Result bounds at call sites

- bound compatibility check descends through enum variant record fields (e.g. Result<T,E>);
- regression bad_generic_enum_bound_call; v4 314, tests/run 140, bootstrap fixpoint.

## generics: recursively validate function-type bounds at call sites

- bound compatibility check descends through fn parameter/return types;
- regression bad_generic_fn_bound; v4 313, tests/run 140, bootstrap fixpoint.

## generics: propagate and validate bounds at generic call sites

- calls check actual/outer generic bound masks against callee declared bounds, recursively through containers/records;
- regressions generic_call_bound_propagation, bad_generic_call_bound; v4 312, check_static 707.

## generics: diagnose non-converging instantiation

- instantiation closure reports non-convergence at fixed-point limit instead of truncating silently;
- regression bad_generic_nonconverge; v4 310, tests/run 140, bootstrap fixpoint.

## generics: instantiation closure propagates concrete type args into generic bodies

- call records track enclosing generic function; concrete outer instances substitute nested call templates;
- fixed-point propagation emits concrete specialization requests for nested generic callees;
- regression generic_spec_closure; v4 309, tests/run 140, check_static 706, bootstrap fixpoint.

## generics: check operations cover declared bounds at definition

- bounded generic type vars distinguish declared bound; body operation constraints must cover full bound;
- invalid narrowing rejected at generic definition; regression bad_generic_bound_op; v4 308, bootstrap fixpoint.

## generics: symbolic type parameters for transitive and recursive specialization

- generic type variables carry their source names for symbolic canonical type names;
- specialized bodies substitute current type-parameter mappings when dispatching nested generic calls;
- regression generic_transitive_specialize; v4 307, tests/run 140, check_static 705, bootstrap fixpoint.

## generics: infer type arguments (including expected return type) and specialize

- call records retain generic argument type-variable ids until after constraint solving;
- concrete inferred type arguments drive monomorphization/dispatch even without explicit type args;
- regression generic_inferred_return_typearg; v4 306, tests/run 140, bootstrap fixpoint.

## generics: substitute type parameters in local annotations and static casts

- lower scalar-annotation helpers and static cast type naming resolve generic type params;
- generic function local bindings unbox per concrete scalar instantiation;
- regression generic_local_type_substitution; v4 305, tests/run 140, bootstrap fixpoint.

## generics: explicit type-argument specialization and type substitution

- explicit type arguments are recorded per call site and per generic callee;
- zero-argument / return-only generic functions now specialize by explicit type arguments;
- lower tracks generic type-parameter substitution for casts in specialized bodies;
- regression generic_explicit_typearg_specialize; v4 304, tests/run 140, bootstrap fixpoint.

## generics: composite-type monomorphization at call sites

- typechecker records canonical observed argument types for every generic call site;
- explicit generic declarations register for specialization even with composite parameter types;
- lower picks specialized functions using call-site type keys (arrays, records, options, functions, enums, newtypes);
- regression generic_composite_specialize; v4 303, tests/run 140, bootstrap fixpoint.

## perf: shared static empty string

- nb_str(..., 0) returns shared immutable empty string;
- self-compile default GC ~1.42s / 313MB; v4 302 passed.

## perf: shared static empty array

- nb_arr_new(0)/nb_arr_new_u(0) return a shared immutable empty array;
- self-compile default GC: 1.66s -> 1.51s, RSS ~311MB;
- bootstrap_new fixpoint, v4 302, tests/run 140.

## perf: incremental GC pointer hash table

- hash table maintained on allocation and backward-shift deletion in sweep;
- removes per-collection hash rebuild; self-compile ~1.66s / 346MB;
- v4 302 passed.

## perf: shrink GC header to 24 bytes

- NbxGcHdr 32B -> 24B (uint8_t mark/kind, drop magic/pad);
- self-compile default GC: 1.8s -> 1.7s, RSS ~346MB;
- bootstrap_new fixpoint, v4 302, tests/run 140.

## perf: adaptive default GC threshold

- default trigger = max(64MB, live/2); explicit NB_GC=n / gc.limit(n) fixed;
- self-compile default GC: 2.3s -> 1.8s, RSS ~374MB;
- bootstrap_new fixpoint, v4 302, tests/run 140, check_static unchanged.

## perf: maintain GC live count/range incrementally

- GC tracks live object count and payload address range during allocation/sweep;
- hash table built directly from GC list, avoiding pre-scan/object-array fill;
- self-compile default GC: 2.8s -> 2.3s, RSS ~326MB;
- bootstrap_new fixpoint, v4 302, tests/run 140, check_static 703/703.

## perf: exact pointer hash for GC marking

- string slice copies bytes (no cross-object interior pointers);
- GC mark uses open-addressing hash keyed by payload address instead of sorting;
- self-compile default GC: time 3.2s -> 2.8s, RSS ~339MB;
- bootstrap_new fixpoint, v4 302, tests/run 140, check_static 703/703.

## perf: combine GC payloads and optimize mark/sort

- runtime: inline string/array/record payload with object allocation;
- GC: fast address range reject, self-payload skip, 16-bit 4-pass radix sort,
  16MB free-list cache cap;
- typecheck: clear module-level caches after analyze;
- stage2 self-compile default GC: RSS 488MB -> 323MB, time 7.0s -> 3.2s;
- bootstrap_new fixpoint (2,929,722 bytes), v4 302, tests/run 140,
  check_static 703/703.

## perf: release compiler tokens/AST/IR early

- stage2/nblc.mud: clear tokens after parse; clear lower IR before generate_c;
- stage2/lower.mud: clear non-entry AST after per-module lowering;
- stage2/tc.mud: clear tokens after parse;
- self-compile peak RSS 488MB -> 442MB; bootstrap fixpoint preserved.

## build: build.py 默认切到 stage2

- `--nblc` 默认优先 `build/bootstrap/nblc(.exe)`，回退 `stage2/bin/nblc1(.exe)`、`stage2/bin/nblc(.exe)`；
- 显式 `--nblc stage0/nblc.py` / `stage1b/bin/nblc` 兼容保留；
- 更新 `docs/bootstrap.md` 与 README。

## build: bootstrap.py 切换到 stage2 主线

- 默认从 `stage1b/seed/nblc.c` 重建引导编译器，编译 `stage2/nblc.mud` 并产出
  `build/bootstrap/nblc`；
- 自举链 `stage1b seed -> stage2 B0 -> B1 -> B2`，B1/B2 C 文本一致；
- 验证/回归继续由 `tests/bootstrap_new.py` 等 tests 脚本负责；
- 更新 `docs/bootstrap.md`。

## docs: guide 更新到 v4 静态现状

- 重写 `spec/guide.md`：type annotations, finite type sets, generics,
  newtype/enum/match, Option/Result/?, UFCS/pipe/defer, std helpers,
  GC default-on/escape, strict diagnostics, known limits。

## feat: set.to_array

- `std/core/set.mud` 新增 `to_array` 并 export；v4 302；
- check_static 703/703；tests/run 140；bootstrap_new 不变 2,924,715 bytes。

## feat: sort.sorted_vec

- `std/core/sort.mud` 新增 `sorted_vec`；v4 301；
- check_static 702/702；tests/run 140；bootstrap_new 不变 2,924,715 bytes。

## feat: gc.disable helper

- `std/core/gc.mud` 新增 `disable()`（limit(0)）；v4 测试 300；
- check_static 702/702；tests/run 140；bootstrap_new 不变 2,924,715 bytes。

## feat: gc.limit(0) 关闭 GC

- `runtime/nbrt_gc.c`: `nb_gc_limit(0)` 设 `nbx_gc_on=0`，负值重新开启；
- `tests/v4/run.py`: stage2 专属 `gc_toggle`；v4 299；
- tests/run 140；bootstrap_new PASS（2,924,715 bytes）；compiler_strict 通过；
  check_static 701/701。

## feat: map.from_arrays

- `std/core/map.mud` 新增 `from_arrays` 并 export；
- `tests/v4/run.py`: stage2 专属 `map_from_arrays`；v4 298；
- bootstrap_new PASS fixpoint（2,924,715 bytes）；tests/run 140；
  compiler_strict 通过；check_static 701/701。

## feat: vec.from_arr

- `std/core/vec.mud` 新增 `from_arr`；
- `tests/v4/run.py`: stage2 专属 `vec_from_arr`；v4 297；
- bootstrap_new PASS fixpoint（2,923,007 bytes）；tests/run 140；
  compiler_strict 通过；check_static 700/700。

## feat: set filter/for_each

- `std/core/set.mud` 新增 `filter`、`for_each`；
- `tests/v4/run.py`: stage2 专属 `set_functional`；v4 296；
- tests/run 140；bootstrap_new PASS（2,921,718 bytes）；compiler_strict 通过；
  check_static 699/699。

## feat: map 函数式辅助

- `std/core/map.mud` 末尾追加 `map_values/filter_keys/for_each` 并 export；
- `tests/v4/run.py`: stage2 专属 `map_functional`；v4 295；
- bootstrap_new PASS fixpoint（2,921,718 bytes）；tests/run 140；
  compiler_strict 通过；check_static 697/697。

## feat: array/vec find_index

- `std/core/array.mud` 与 `std/core/vec.mud` 末尾追加 `find_index`；
- `tests/v4/run.py`: stage2 专属 `array_vec_find_index`；v4 294；
- bootstrap_new PASS fixpoint（2,916,251 bytes）；tests/run 140；
  compiler_strict 通过；check_static 694/694。

## feat: str 标量特化分派

- `stage2/lower.mud`: `__static_type_name` 支持 `K_STR` 返回 `"str"`；
- `tests/v4/run.py`: stage2 专属 `generic_str_specialize`；v4 293；
- bootstrap_new PASS fixpoint（2,913,370 bytes）；tests/run 140；
  compiler_strict 通过；check_static 692/692。

## feat: ? 支持 Result/Option 类型别名

- `stage2/parser.mud`: 预扫描顶层 type alias 到 Result/Option 的映射，
  `expr?` 在返回类型为别名时正确脱糖；
- `tests/v4/run.py`: stage2 专属 `try_alias`；v4 292；
- bootstrap_new PASS fixpoint（2,913,053 bytes）；tests/run 140；
  compiler_strict 通过；check_static 692/692。

## feat: set 关系辅助

- `std/core/set.mud` 新增 `is_subset/is_superset/equals`；
- `tests/v4/run.py`: stage2 专属 `set_relations`；v4 291；
- tests/run 140；bootstrap_new PASS（2,903,887 bytes）；compiler_strict 通过；
  check_static 692/692。

## chore: 基准脚本默认 NB_GC=0 逃生口

- `tools/bench.py`: benchmark 子进程 `NB_GC` 默认 `0`；
- `tests/perf.py`: perf/bootstrap 子进程 `NB_GC` 默认 `0`；
- 普通程序仍默认 GC 开启；`tests/perf.py --skip-bootstrap --repeats 1` 通过。

## feat: array/vec any/all

- `std/core/array.mud` 与 `std/core/vec.mud` 末尾追加 `any`/`all`；
- `tests/v4/run.py`: stage2 专属 `array_vec_any_all`；v4 290；
- bootstrap_new PASS fixpoint（2,903,887 bytes）；tests/run 140；
  compiler_strict 通过；check_static 689/689。

## test: GC 现代容器回收回归

- `tests/v4/run.py`: stage2 专属 `gc_modern_containers`（map/set/sort 分配
  与回收断言）；v4 289；
- `NB_GC=stress` 手动验证通过；bootstrap_new PASS（2,898,234 bytes）；
  tests/run 140；compiler_strict 通过；check_static 685/685。

## feat: 命名类型集约束的泛型特化

- `stage2/lower.mud`: 收集模块内 `__typeset` 命名类型集到 `__concept_dom`；
  泛型约束为命名 concept 时展开为具体标量域并特化；
- `tests/v4/run.py`: `generic_concept_specialize`；v4 288；
- bootstrap_new PASS fixpoint（2,898,234 bytes）；tests/run 140；
  compiler_strict 通过；check_static 685/685。

## feat: vec 函数式辅助

- `std/core/vec.mud` 末尾追加 `map_vec/filter_vec/reduce_vec/for_each_vec`；
- `tests/v4/run.py`: stage2 专属 `vec_functional`；v4 287；
- bootstrap_new PASS fixpoint（2,891,212 bytes）；tests/run 140；
  compiler_strict 通过；check_static 685/685。

## feat: array 函数式辅助

- `std/core/array.mud` 末尾追加 `map_arr/filter/reduce/for_each` 并 export；
- `tests/v4/run.py`: stage2 专属 `array_functional`；v4 286；
- bootstrap_new PASS fixpoint（2,884,920 bytes）；tests/run 140；
  compiler_strict 通过；check_static 681/681。

## feat: map 泛型键与 int 哈希

- `std/core/map.mud`: 键类型 `K` 泛型化，新增 `__is_int`/`__hash_key`；
  int 键参与哈希探测，str 保持 FNV-1a；
- `tests/v4/run.py`: `map_int_hash`；v4 285；
- bootstrap_new PASS fixpoint（2,878,298 bytes）；tests/run 140；
  compiler_strict 通过；check_static 677/677。

## feat: Result to_array/contains/flatten

- `std/core/result.mud` 末尾追加 `to_array`、`contains`、`flatten` 并 export；
- `tests/v4/run.py`: stage2 专属 `result_more`；v4 284；
- tests/run 140；bootstrap_new PASS（2,875,927 bytes）；compiler_strict 通过；
  check_static 671/671。

## feat: sort 改为稳定归并排序

- `std/core/sort.mud`: `sorted_by` 改为自底向上稳定归并排序；
- `tests/v4/run.py`: stage2 专属 `sort_merge`；v4 283；
- tests/run 140；bootstrap_new PASS（2,875,927 bytes）；compiler_strict 通过；
  check_static 671/671。

## feat: 泛型 set<T>

- `std/core/set.mud` 改为泛型 map<T,int> 封装，接口支持 int/str 等键；
- `tests/v4/run.py`: stage2 专属 `set_generic`；v4 282；
- tests/run 140；bootstrap_new PASS（2,875,927 bytes）；compiler_strict 通过；
  check_static 671/671。

## feat: set 集合代数与 sort.floats

- `std/core/set`: 新增 `from_arr/union/intersect/difference`；
- `std/core/sort`: 新增 `floats`；
- `tests/v4/run.py`: stage2 专属 `set_algebra_sort_floats`；v4 281；
- tests/run 140；bootstrap_new PASS（2,875,927 bytes）；compiler_strict 通过；
  check_static 671/671。

## feat: 单类型显式泛型调用特化

- `stage2/typecheck.mud`: 显式泛型 `fn_pos` 使用 `g:` key，单标量类型调用
  也进入 `auto_types`；
- `stage2/lower.mud`: 泛型 lambda 优先使用 `g:` key 的特化域；
- `tests/v4/run.py`: `generic_single_call_specialize`；v4 280；
- bootstrap_new PASS fixpoint（2,875,927 bytes）；tests/run 140；
  compiler_strict 通过；check_static 671/671。

## feat: 无界显式泛型的调用点标量特化

- `stage2/typecheck.mud`: 为标量/泛型直通签名的显式泛型 lambda 注册
  `fn_pos`，调用点类型写入 `auto_types`；
- `stage2/lower.mud`: 无显式标量约束的泛型参数使用 `auto_types` 特化域；
- `tests/v4/run.py`: `generic_inferred_scalar_specialize`；v4 279；
- bootstrap_new PASS fixpoint（2,874,500 bytes）；tests/run 140；
  compiler_strict 通过；check_static 671/671。

## feat: 有限标量约束显式泛型特化

- `stage2/lower.mud`: `__lower_lambda` 从 `generics`/`generic_bounds` 提取
  具体标量类型集（int/float/str），构造参数特化域并复用 `__spec_make`；
  直接调用经 `__spec_target` 分派到专用函数；
- `tests/v4/run.py`: stage2 专属 `generic_scalar_specialize`；v4 278；
- bootstrap_new PASS fixpoint（2,859,139 bytes）；tests/run 140；
  compiler_strict 通过；check_static 671/671。

## feat: 标准库 std/core/set

- 新增 `stage2/std/core/set.mud`：字符串集合（map<str,int> 封装）；
- `tests/v4/run.py`: stage2 专属 `set_module`；strict_std 加入 set；
  v4 277（stage1b 213）；
- bootstrap_new PASS fixpoint（2,850,347 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## test: GC 大对象回收回归

- `tests/v4/run.py`: stage2 专属 `gc_large_objects`；v4 276（stage1b 213）；
- bootstrap_new PASS（2,850,347 bytes）；tests/run 140；compiler_strict 通过；
  check_static 659/659。

## feat: string.compare 与 sort.strs

- `std/core/string.mud` 末尾追加 `compare(a,b)`（保持旧行号），加入 export；
- `std/core/sort.mud` 新增 `strs`；
- `tests/v4/run.py`: stage2 专属 `string_compare_sort`；v4 275（stage1b 213）；
- tests/run 140；bootstrap_new PASS（2,850,347 bytes）；compiler_strict 通过；
  check_static 659/659。

## feat: 标准库 std/core/sort

- 新增 `stage2/std/core/sort.mud`：`sorted_by<T>(arr<T>, fn(T,T)->int)`
  （稳定插入排序、返回新数组）与 `ints(arr<int>)`；
- `tests/v4/run.py`: stage2 专属 `sort_module`；strict_std_stage2_clean
  加入 sort；v4 274（stage1b 213）；
- bootstrap_new PASS fixpoint（2,850,347 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## feat: for 支持 map / vec 迭代

- `runtime/nbrt_data.c`: `nb_iter_len`/`nb_iter_at` 识别 map 形状（返回键）
  与 vec 形状（分块取元素）；arr/str 行为不变；
- `stage2/typecheck.mud`: `__for` 允许 K_REC 的 map/vec 形状并推导元素类型；
- `tests/v4/run.py`: stage2 专属 `for_map_vec`；v4 273（stage1b 213）；
- bootstrap_new PASS fixpoint（2,850,347 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## test: GC 循环引用回收回归

- `tests/v4/run.py`: stage2 专属 `gc_cycle_reclaim`（默认 GC + 小阈值下
  record 自环/字符串回收与 live 上界断言）；v4 272（stage1b 213）；
- bootstrap_new PASS fixpoint（2,842,985 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## feat: 语法冻结基线 Library Syntax 1.0

- 新增 `docs/syntax-freeze.md`：冻结 v4 静态语法/保留字/标准库约定；
- `tests/v4/run.py`: stage2 专属 `syntax_freeze_smoke` 与
  `bad_defer_keyword`；v4 271（stage1b 213）；
- bootstrap_new PASS fixpoint（2,842,985 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## feat: GC 默认启用（arena -> GC 默认路径）

- `runtime/nbrt_gc.c`: `nbx_gc_on` 默认 1；`nbx_gc_init_env` 对未设置/空
  `NB_GC` 默认开启，`NB_GC=0`/`off` 关闭，`stress`/数值阈值保持；
- 生成程序启动顺序已为 `nb_startup` -> `nb_gc_set_stack_base` ->
  `nb_gc_add_globals` -> 模块初始化；默认 GC 下 stress/回收测试通过；
- `tests/v4/run.py`: stage2 专属 `gc_default_reclaim`（默认开启 + 小阈值
  回收断言），v4 269（stage1b 213）；
- bootstrap_new PASS fixpoint（2,842,985 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## feat: 管道运算符 |>

- `stage2/parser.mud`: `__parse_pipe` 低优先级左结合，`x |> f` =>
  `f(x)`，`x |> f(a)` => `f(x,a)`；`__parse_bitor` 避开 `|>`；新增
  `__parse_pipe` 标注，check_static 659/659；
- `tests/v4/run.py`: stage2 专属 `pipe_operator`（run_it 输出 8/12）；
  v4 268（stage1b 213）；
- bootstrap_new PASS fixpoint（2,842,985 bytes）；tests/run 140；
  compiler_strict 通过；check_static 659/659。

## feat: 泛型 UFCS 显式类型实参

- `stage2/parser.mud`: `x.f<T...>(args...)` 识别并前置接收者，脱糖为
  `f<T...>(x, args...)`；模块调用不受影响；
- `tests/v4/run.py`: stage2 专属 `ufcs_generic`（run_it 输出 5/12）；
  v4 267（stage1b 213）；
- bootstrap_new PASS fixpoint（2,837,817 bytes）；tests/run 140；
  compiler_strict 通过；check_static 658/658。

## feat: `?` 错误传播运算符

- `stage2/parser.mud`: `expr?` parser 期脱糖为块表达式（临时绑定 + 条件早
  返回 + 取 value），按外层 lambda 返回标注区分 Result（`k == 1` 返回
  `record[k:1,error:...]`）与 Option（`has == 0` 返回 `record[has:0]`）；
  早返回前插入当前 defer；新增 `__try_sugar` 标注，check_static 658/658；
- `tests/v4/run.py`: stage2 专属 `try_operator`（run_it 8 行）与
  `bad_try_annotation`；v4 266（stage1b 213）；
- bootstrap_new PASS fixpoint（2,836,638 bytes）；tests/run 140；
  compiler_strict 通过；check_static 658/658。

## feat: defer 作用域清理语法糖

- `stage2/parser.mud`: 新增保留字 `defer`；parser 期块作用域脱糖，LIFO 在
  块正常结束/return/break/continue 前发射；return 值先存临时，块尾值表达
  式保持语义；新增 `__defer_any`/`__defer_emit` 标注；
- `tests/v4/run.py`: stage2 专属 `defer_scope`（run_it 8 行输出）与
  `bad_defer_outside`；v4 264（stage1b 213）；
- bootstrap_new PASS fixpoint（2,810,862 bytes）；tests/run 140；
  compiler_strict 通过；check_static 657/657。

## feat: UFCS 方法调用语法糖

- `stage2/parser.mud`: `__scan_ufcs` 预扫描顶层 let/var 名与 import 别名；
  postfix `.name(...)` 在 name 为顶层函数且接收者不是 import 模块别名时
  脱糖为 `name(recv, args...)`；模块调用保持原样；新增两个 parser 辅助
  函数标注，check_static 655/655；
- `tests/v4/run.py`: stage2 专属 `ufcs_method`（run_it 输出 8/ok）；
  v4 262（stage1b 213）；
- bootstrap_new PASS fixpoint（2,782,383 bytes）；tests/run 140；
  compiler_strict 通过；check_static 655/655。

## feat: 枚举 match 标签匹配与穷尽性检查

- `stage2/typecheck.mud`: K_ENUM subject 的 match 接受 int 字面量作为变体
  tag 模式与 `_` 通配；校验 tag 存在，无 `_` 时检查全部变体覆盖，缺失/非法
  模式报 hard error；
- `runtime/nbrt_value.c`: `nb_match_int` 对 record 首字段 `k` 为 int 的枚举
  值按 k 比较；普通 int 行为不变；
- `tests/v4/run.py`: stage2 专属 `enum_match`（run_it 输出 20/30）/
  `bad_enum_match_exhaustive`；v4 261（stage1b 213）；
- bootstrap_new PASS fixpoint（2,771,175 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## feat: Result map_or / map_or_else

- `stage2/std/core/result.mud`: 新增 `map_or` / `map_or_else`；
- `tests/v4/run.py`: stage2 专属 `result_map_or`（run_it 输出 6/7/9）；
  v4 259（stage1b 213）；
- 无编译器源码改动；tests/v4 stage2 259 passed；tests/run 140；
  check_static 654/654。

## feat: Result / Option 互转

- `stage2/std/core/result.mud`: 导入 option，新增 `to_option` /
  `from_option`；
- `tests/v4/run.py`: stage2 专属 `result_option`（run_it 输出 4/4）；
  v4 258（stage1b 213）；
- 无编译器源码改动；tests/v4 stage2 258 passed；tests/run 140；
  check_static 654/654。

## feat: Result unwrap / expect / unwrap_err

- `stage2/std/core/result.mud`: 绑定 `nb_panic` 并新增 `unwrap` / `expect` /
  `unwrap_err`；
- `tests/v4/run.py`: stage2 专属 `result_unwrap`（run_it 输出 3/3/e）；
  v4 257（stage1b 213）；
- 无编译器源码改动；tests/v4 stage2 257 passed；tests/run 140；
  check_static 654/654。

## feat: stage2 命名类型集约束（concept）

- `stage2/parser.mud`: `type Name = <T1, ...>;` 解析为 `__typeset` 类型节点；
  泛型参数约束 `:` 后支持 `<...>` 或单个具名约束；`__looks_like_generic_params`
  同步支持具名约束扫描；`-ast` 输出概念定义；
- `stage2/typecheck.mud`: 新增 `__concept_mask<map<str,int>>`；预扫描概念
  定义时把其类型集成员 mask OR 后登记；`__bound_mask` 优先解析具名概念；
  analyze 开头清空；
- `tests/v4/run.py`: stage2 专属 `concept_type_set` / `bad_concept_type_set`；
  v4 256（stage1b 213）；
- bootstrap_new PASS fixpoint（2,761,609 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## feat: Result or_else / or_with

- `stage2/std/core/result.mud`: 新增 `or_else` / `or_with` 组合子；
- `tests/v4/run.py`: stage2 专属 `result_or`（run_it 输出 7/5）；
  v4 254（stage1b 213）；
- 无编译器源码改动；tests/v4 stage2 254 passed；tests/run 140；
  check_static 654/654。

## feat: newtype 数值运算与比较

- `stage2/typecheck.mud`: `__binary` / `__unary` / `__compare` 支持同一种
  newtype 的数值运算、一元负号、相等与大小比较；结果保持 newtype 名义类型；
  不同 newtype 或与底层类型混用报 type mismatch；运行时仍为底层 NbVal；
- `tests/v4/run.py`: stage2 专属 `newtype_ops`（run_it 输出 -6/1）与
  `bad_newtype_mix`；v4 253（stage1b 213）；
- bootstrap_new PASS fixpoint（2,754,268 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## feat: Result 组合子

- `stage2/std/core/result.mud`: 新增 `unwrap_or_else`、`map`、`map_err`、
  `and_then`；map/map_err/and_then 使用 `ok<T,E>/err<T,E>` 构造返回 enum，
  利用泛型枚举统一与函数类型参数；
- `tests/v4/run.py`: stage2 专属 `result_combinators`（run_it 输出
  v=5/7/ok/11）；v4 251（stage1b 213）；
- 无编译器源码改动；tests/v4 stage2 251 passed；tests/run 140；
  check_static 654/654。

## feat: std/core/result 泛型 Result 与泛型枚举统一

- `stage2/std/core/result.mud`: 新增泛型标签联合 `Result<T,E>` 及
  `ok/err/is_ok/is_err/unwrap_or`；
- `stage2/typecheck.mud`: `__subst_type` 支持 K_ENUM（及 K_REC 保留 tag）；
  `__unify_d` 对 K_ENUM↔K_ENUM 按相同 tag 统一变体 record 字段，修复泛型
  函数返回泛型枚举时未显式类型实参的推断 unresolved；
- `tests/v4/run.py`: stage2 专属 `result_std`（run_it 输出 1/0/5/9）；
  strict_std_stage2_clean 增加 result 导入；v4 250（stage1b 213）；
- bootstrap_new PASS fixpoint（2,746,075 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## feat: stage2 export 名单允许类型声明

- `stage2/modules.mud`: scan_top_level 记录顶层 `type`/`enum` 名到
  `type_names`；export 校验接受 top_bindings 或 type_names 中的名字；
  写回 info.exports 前过滤 type_names，类型不进入运行时模块记录/代码生成
  导出字段；未知名字仍报 not a top-level binding；
- `tests/v4/run.py`: stage2 专属 `export_type` / `bad_export_type`；
  v4 249（stage1b 213）；
- bootstrap_new PASS fixpoint（2,740,840 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## fix: 非泛型递归类型别名

- `stage2/typecheck.mud`: 所有非 newtype 的类型别名（含 params 为空）统一
  登记到 `__galias_cache`，由泛型别名实例化路径处理；params 为空时复用占位
  K_REC 机制，支持 `type Node = record[value: int, next: Node?]` 递归别名；
- `tests/v4/run.py`: stage2 专属 `recursive_alias`；v4 247（stage1b 213）；
- bootstrap_new PASS fixpoint（2,737,149 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## feat: stage2 泛型类型声明约束

- `stage2/ast.mud`: `Node.TypeAlias` / `Node.EnumDecl` 新增
  `param_bounds: arr<arr<NodeType>>`；
- `stage2/parser.mud`: 类型别名/枚举泛型参数解析保存 bounds；
- `stage2/typecheck.mud`: 新增 `__check_type_bounds`（按 `__bound_mask`
  检查实参 kind 是否满足每个类型参数约束）；galias / genum / gnew 模板缓存
  保存 `bounds`，实例化时在缓存查找前检查约束，违反报 type mismatch；
- `tests/v4/run.py`: stage2 专属 `generic_type_bounds` /
  `bad_generic_type_bounds`，以及 `bad_generic_enum_bound` /
  `bad_generic_newtype_bound`；v4 246（stage1b 213）；
- bootstrap_new PASS fixpoint（2,737,849 bytes）；tests/run 140；
  compiler_strict 通过；check_static 654/654。

## feat: stage2 泛型 newtype

- `stage2/typecheck.mud`: 新增 `__gnew_cache<map<str,record[params:arr<str>,
  body:NodeType]>>` 与 `__gnew_inst<map<str,int>>`；带 params 的 `new` 别名
  注册模板；`__ann_type_base` 求值实参并缓存 K_NEWTYPE 实例（a=实例化底层
  类型），按名称+实参 id 区分名义身份；analyze 清空缓存；
- `stage2/parser.mud`: `__scan_type` 对命名类型支持 `<T1,...>` 实参，
  修复嵌套泛型在 cast/lookahead 中被误判为比较的问题；
- `tests/v4/run.py`: stage2 专属 `generic_newtype` /
  `bad_generic_newtype`；v4 242（stage1b 213）；
- bootstrap_new PASS fixpoint（2,732,112 bytes）；tests/run 140；
  compiler_strict 通过；check_static 653/653。

## feat: stage2 newtype 名义新类型

- `stage2/ast.mud`: `Node.TypeAlias` 新增 `is_new: int`；
- `stage2/parser.mud`: `type Name = new Type;` 解析/格式化；
- `stage2/typecheck.mud`: 新增 `K_NEWTYPE = 13`、`__tk_name`、newtype
  `__newtype_cache` 与 `__underlying`；模块预扫描注册 newtype 节点（a=底层
  类型）；`__ann_type_base` 优先解析 newtype；newtype 仅与同一 newtype
  兼容，不能隐式赋值给底层/其他 newtype；cast 到 newtype 检查源与底层
  兼容，cast 到内置类型时解包底层；`__compat`/`__join` 处理名义类型；
- 运行时表示擦除为底层 NbVal；lower 无需改动；
- `tests/v4/run.py`: stage2 专属 `newtype_basic`（run_it）/
  `bad_newtype_assign` / `bad_newtype_cast`；v4 240（stage1b 213）；
- bootstrap_new PASS fixpoint（2,723,030 bytes）；tests/run 140；
  compiler_strict 通过；check_static 653/653。

## feat: stage2 递归泛型类型别名

- `stage2/typecheck.mud`: 新增 `__galias_inst<map<str,int>>`；泛型别名实参
  求值后构造 name:id:id... key 并缓存实例；body 为 record 时先创建占位
  K_REC（字段类型暂为 unknown）并登记缓存，再解析字段类型并回填 xs，支持
  `type List<T> = record[value: T, next: List<T>?]` 递归泛型别名；非 record
  body 解析后写入缓存；analyze 清空实例缓存；
- `tests/v4/run.py`: stage2 专属 `recursive_generic_alias`；v4 237
  （stage1b 213）；
- bootstrap_new PASS fixpoint（2,712,152 bytes）；tests/run 140；
  compiler_strict 通过；check_static 652/652。

## feat: stage2 递归泛型枚举与实例缓存

- `stage2/typecheck.mud`: 新增 `__genum_inst<map<str,int>>`；泛型枚举实例化
  先求值类型实参并构造稳定 key（name:id:id...），命中缓存直接返回；首次
  实例化先建占位 K_ENUM 节点写入缓存，再解析变体字段并回填 xs/ys，支持
  递归泛型枚举（Tree<T> 字段引用自身）；analyze 开头清空实例缓存；
- `tests/v4/run.py`: stage2 专属 `recursive_generic_enum`；v4 236
  （stage1b 213）；
- bootstrap_new PASS fixpoint（2,704,559 bytes）；tests/run 140；
  compiler_strict 通过；check_static 652/652。

## feat: stage2 泛型枚举声明

- `stage2/ast.mud`: `Node.EnumDecl` 新增 `params: arr<str>`；
- `stage2/parser.mud`: `enum Name<T, ...>` 解析泛型参数并输出到 `-ast`；
- `stage2/typecheck.mud`: 新增 `__genum_cache<map<str,record[params:arr<str>,
  variants:...]>>`；模块预扫描对带 params 的枚举缓存模板；`__ann_type_base`
  解析 `Maybe<int>` 时按实参建立活动类型变量映射并实例化 K_ENUM 及各变体
  record（隐式 k 字段 + tag + 字段类型替换）；支持标签收窄访问字段；
- `tests/v4/run.py`: stage2 专属 `generic_enum` / `bad_generic_enum`；
  v4 235（stage1b 213）；
- bootstrap_new PASS fixpoint（2,701,880 bytes）；tests/run 140；
  compiler_strict 通过；check_static 652/652。

## feat: stage2 泛型类型别名

- `stage2/ast.mud`: `Node.TypeAlias` 新增 `params: arr<str>`；
- `stage2/parser.mud`: 类型别名名后可跟 `<A, B>` 泛型参数；`__parse_type`
  对命名类型支持 `<T1,T2>` 实参列表；`-ast` 输出保留泛型别名与实参；
- `stage2/typecheck.mud`: 新增 `__galias_cache<map<str,record[params:arr<str>,
  body:NodeType]>>`；解析带参数的别名时求值实参并压入 `__tparam_active`，
  递归解析 body 后弹出；非泛型别名继续走 `__alias_cache`；支持别名组合
  （如 `type IntPair = Pair<int, str>;`）与 `Box<T> = Option<T>`；
- `tests/v4/run.py`: stage2 专属 `generic_type_alias` /
  `bad_generic_type_alias`；v4 233（stage1b 213）；
- bootstrap_new PASS fixpoint（2,691,799 bytes）；tests/run 140；
  compiler_strict 通过；check_static 652/652。

## feat: stage2 显式泛型调用类型实参

- `stage2/ast.mud`: `Node.Call` 新增 `type_args: arr<NodeType>`；
- `stage2/parser.mud`: 新增 `__looks_like_generic_call`，后缀 `<...>(`
  解析为带类型实参调用并调用 `__call(..., targs)`；`-ast` 格式化输出
  `callee<types>(args)`；普通调用补 `[]`；
- `stage2/typecheck.mud`: Call 记录标注同步 `type_args`；`__call` 在
  `type_args` 非空时校验目标为泛型函数、类型实参数量匹配、类型实参经
  `__ann_type` 后满足泛型变量 mask 约束，并用实际类型替换参数/返回类型
  （不再新生变量推断）；非泛型函数带类型实参报 type mismatch；
- `stage2/lower.mud`: Call 记录标注同步 `type_args`；
- `tests/v4/run.py`: stage2 专属 `explicit_call_type_args` /
  `bad_explicit_call_type_arg`；v4 231（stage1b 213）；
- bootstrap_new PASS fixpoint（2,683,466 bytes）；tests/run 140；
  compiler_strict 通过；check_static 652/652。

## feat: stage2 顶层类型别名 type

- `stage2/ast.mud`: 新增 `K_TYPE_ALIAS = 41` 与 `Node.TypeAlias { line, col,
  name, type: NodeType }`，`kind_name` 映射 "TypeAlias"；
- `stage2/parser.mud`: 顶层 `type Name = Type;` 解析、格式化；名称要求大写开头；
- `stage2/typecheck.mud`: 模块预扫描阶段在 enum 注册之后、预声明之前把别名
  `__ann_type(type)` 写入 `__alias_cache`；`__stmt` 忽略 TypeAlias；
- `stage2/lower.mud`: 忽略 TypeAlias（静态擦除）；
- `tests/v4/run.py`: stage2 专属 `type_alias` / `bad_type_alias`；v4 229
  （stage1b 213）；
- bootstrap_new PASS fixpoint（2,673,857 bytes）；tests/run 140；
  compiler_strict 通过；check_static 651/651。

