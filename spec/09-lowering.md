# 降级规范（AST → C）（冻结 v3.33；§2/§3/§5 随 v3.36 的帧优化更新）

## 0. 为什么这份文件必须存在

`06-roadmap.md` 的 fixpoint 判据是：**stage0 与 S1 对同一份源码产出的 C 文本逐字节相同**。这不是"行为一致"，是字面相同。

所以降级的每一步都必须**唯一**：临时变量怎么编号、作用域指针怎么存、标签怎么起、C 里的空行放哪，全部写死。本文档就是这份唯一解。

两条硬规则：

1. **产物里不许出现编译器版本、时间戳、绝对路径、随机数。** 任何"每次编译都可能不同"的东西都会让 fixpoint 永远不成立。
2. **处理顺序由依赖图决定**，不由文件名排序、不由哈希表遍历顺序决定。

## 1. 值的 C 表示

```c
typedef struct { int64_t tag; union { int64_t i; double f; void *p; } u; } NbVal;
```

16 字节。tag 见 `01-semantics.md` §2（0 int / 1 str / 2 arr / 3 rec / 4 function / 5 null / 6 handle / 7 float）。

堆对象（都在 arena 上）：

```c
typedef struct { char *bytes; int64_t len; } NbStr;
typedef struct { int64_t len; NbVal *items; } NbArr;
typedef struct { int64_t n; const char *const *names; const int64_t *klens; } NbShape;
typedef struct { const NbShape *shape; NbVal *vals; } NbRec;
typedef struct { void *code; NScope *env; int64_t arity; } NbClosure;
```

**记录的静态形状（v3.43）**：字段名与长度在**编译期**（`lower`）生成静态表
（`static const char *const nbx_shn_K[]` / `static const int64_t nbx_shk_K[]` /
`static const NbShape nbx_shd_K`），对象只留 `shape` 指针与 `n*16` 字节的值数组
（`vals`）。字段名不再按对象复制、字段区不再带 `key/klen`（每个字段 32 B → 16 B）。
`nb_field_c` 的每调用点下标缓存仍然保留，判定从"比较字段的 klen/key"改成
"比较 shape 里的名字表"。

`NbRec.hint` 与 `NbField` 已删（v3.43）。旧接口 `nb_rec_new(n)` + `nb_rec_key`
仍保留在 runtime 里（建一个运行期 shape）——冻结的 stage0 与旧编译器产出的 C
还在用它们；新编译器只发 `nb_rec_new_shape(&nbx_shd_K)`。

`null` 用 tag 单独表示，不用 NULL 指针。

**槽位未初始化**用 tag `-1`（v3.36 起 `u.p` 不再借用，名字改从作用域的静态
名字表取，见 §2）：

```c
memset(slots, 0xFF, n * sizeof(NbVal));   /* tag = -1, frozen 也无所谓 */
```

## 2. 帧与作用域

```c
typedef struct NScope {
    struct NScope *parent;
    int64_t        n;
    NbVal         *slots;
    const char *const *names;   /* 编译期静态表：槽位名（panic 文本用） */
    const uint8_t     *frozen;  /* 编译期静态表：1 = 只读 */
} NScope;
```

- 有绑定的块 `{ }` 分配一个 NScope，包括函数体本身。`parent` 指向上层块。
- 槽位号由编译器按块内 `let` / `var` 的出现顺序分配：`0, 1, 2, …`。
- **闭包捕获的是 `cur` 指针本身**，所以被捕获的块必须活得比函数调用长——arena 上分配，不释放。
- 因为 `parent` 链把"局部块"和"捕获来的块"串成同一条链，**取槽位只需要一条规则**：从 `cur` 沿 `parent` 走 `depth` 步，取第 `idx` 个槽。

### 2.0 帧的三条成本规则（v3.36）

一次自举（stage1 编译自己）会执行 **2200 万次建块、2900 万次建槽**。所以
"每个块都从 arena 建 NScope、每个槽都 `nb_slot_def`" 是编译器自身最大的
开销：实测占运行时间的 45 %，并让一次自举的峰值内存到 2.2 GB。v3.36 定了
三条规则，它们只影响产物形状，不影响任何可观察语义：

1. **没有绑定的块不建作用域。** 块内一个 `let`/`var` 都没有时，`cur` 不变，
   也不压 `depth`：`depth` 是编译期从作用域链尾数出来的，少一层就自动少
   一层，**不需要额外的重映射**。
2. **名字与冻结位是编译期静态表**，不再是运行期数据：每个作用域两张
   `static const` 数组（`nbx_nm_*` / `nbx_fr_*`），在函数头声明一次。
   于是 `nb_slot_def` 被彻底删掉（它原本只干"分配名字 + 记 frozen"）。
3. **不逃逸的作用域放 C 栈上**：函数头声明 `NScope nbx_sc_*; NbVal
   nbx_sl_*[n];`，块入口只调 `nb_scope_stack`（5 条 store + 一次
   `memset(slots, 0xFF, …)`）。逃逸的（被闭包捕获）才用 arena。

   "是否逃逸"由编译器判定，规则是**保守的**：块体内（含更深层）出现过任何
   `lmb` ⇒ 这个作用域的 `cur` 可能被闭包带走 ⇒ 走 arena。函数体本身同理。
   槽位数 > 64 的作用域一律走 arena，避免深递归时把 C 栈吃穿。
4. **无嵌套 `lmb` 的函数把顶层与块内绑定放 C 局部变量（v3.51）。**
   解析期在 `Lambda` 节点记 `has_lmb`（函数体里含不含嵌套 `lmb`）。`has_lmb=0`
   时函数里没有任何闭包会捕获局部绑定，降级器把该函数顶层（参数 + 顶层
   `let`/`var`）以及各块内的 `let`/`var` 都改成 C 局部变量
   `NbVal nbx_lv_*` / `nbx_lvb_*`（唯一名，声明在函数头）：
   - 参数直接 `v = argv[i];`；其他局部声明初始化成 `tag = NB_TAG_UNINIT`，
     块入口再写一次 `v.tag = NB_TAG_UNINIT`（循环每轮语义同新槽位）；
   - 读走 `nbx_lget(&v, "x")`（保留 `uninitialized: x`）；参数已知已初始化，
     直接读 `v`；写 `v = e;`；给 `let` 赋值走 `nbx_lset_ro(&v, e, "x")`
     （保留 `immutable: x`）；
   - 运行期仍保留每层一个**空** `NScope`（`nb_scope_stack(..., NULL, 0, NULL, NULL)`），
     只为了 `depth` 编号不变：外层闭包/模块绑定的 `nbx_sget(cur, depth, idx)`
     规则完全不动。被闭包捕获的函数或块仍走上面 1–3 条。
5. **模块顶层绑定放文件级 C 全局变量（v3.52）。** 每个模块 init 的顶层
   `let`/`var` 不再占模块作用域槽位，而是声明为文件级
   `static NbVal nbx_g_<mangled>_<k> = {NB_TAG_UNINIT, {0}};`，模块 init 与
   模块内函数都直接读写该全局变量；模块 init 仍保留一个（槽位不再使用的）
   heap `NScope` 作为闭包 env 链的占位，保证 `depth` 编号与旧产物一致。
   `export` 仍是初始化时把值快照写进模块记录（记录 `frozen=1`），语义不变。
6. **顺序初始化后的读免检（v3.52）。** 对第 4/5 条的本地变量/模块全局：
   一条 `let`/`var x = e` 语句降级完（值求值并写入之后）就把该绑定的读标记为
   "已初始化"，后续代码直接读变量；`e` 内部对 `x` 自身的读发生在标记之前，
   仍走 `nbx_lget`，保留 `uninitialized: x`（`panic_uninitialized` 用例）。
   块内绑定每次块入口仍先重置 `tag=NB_TAG_UNINIT`，保证循环多轮语义。

`nb_scope_new` / `nb_scope_stack` 的签名（§11 的私有契约）：

```c
NScope *nb_scope_new(NScope *parent, int64_t n,
                     const char *const *names, const uint8_t *frozen);
NScope *nb_scope_stack(NScope *s, NScope *parent, NbVal *slots, int64_t n,
                       const char *const *names, const uint8_t *frozen);
```

名字表一旦离开 `nb_slot_def` 就只剩一个用途：panic 文本（`uninitialized: x`
/ `immutable: x`）。所以它是 `const char *const *`，不需要 `NbStr`。

这就是 `01-semantics.md` §3.1 允许的那个优化，而且它彻底消掉了运行期的名字查找：**运行期没有名字，只有 `(depth, idx)`。**

### 2.1 名字解析在编译期

对一个 `Sym`，编译器沿作用域链找到最近的同名槽位，记下 `(depth, idx)`。**找不到就是编译错误 `unbound: x`**（不是 panic）。

这条改变了 `01` 早先的表述（原来说 `unbound` 是运行期 panic），理由：

- 运行期查名字要维护"名字 → 槽"的表，那是编译器里那张被设计掉的表搬了个位置。
- 查名字时的深度遍历是纯开销，编译期算好是零开销。
- 拼错名字在编译期报错，比跑到一半才崩好。

**代价**：一个块里的绑定必须在**处理该块的语句之前**全部收集。于是同一块内引用后面才声明的名字，不再是 `unbound`，而是 `uninitialized: x`（槽位已存在但还没赋值）。这条差异写进 `01` §3.4。

## 3. 生成的 C 的形状

每个 nblang 函数 → 一个 C 函数：

```c
static NbVal fn_<k>(NScope *env, NbVal *argv, int64_t argc);
```

- `<k>` 是按**降级顺序**分配的函数编号，从 0 起，一个模块内递增，再按模块初始化顺序跨模块递增。
- 不用 `...` 变参，不用按 arity 生成多个原型：`argv` 是指向实参数组的指针。统一形状才能保证两份实现写出一模一样的签名。
- 函数体第一件事是建自己的块：

```c
static NbVal fn_3(NScope *env, NbVal *argv, int64_t argc) {
    NbVal t0, t1, t2;                 /* §4：临时值 */
    NbVal a0[2];                      /* §4：实参数组 */
    static const char *const nbx_nm_0[] = {"a", "b"};   /* §2.0 规则 2 */
    static const uint8_t nbx_fr_0[] = {1, 1};
    NScope nbx_sc_0;                  /* §2.0 规则 3（不逃逸时） */
    NbVal nbx_sl_0[2];
    NScope *cur = nb_scope_stack(&nbx_sc_0, env, nbx_sl_0, 2,
                                 nbx_nm_0, nbx_fr_0);
    (void)cur;
    nb_arity(argc, 2);
    nb_slot_set(cur, 0, 0, argv[0]);  /* 参数只赋值：槽位在作用域里已经有了 */
    ...
    return t2;
}
```

逃逸的函数体把 `nb_scope_stack(…)` 换成
`nb_scope_new(env, 2, nbx_nm_0, nbx_fr_0)`，其余一字不差。

- 每个模块的顶层语句 → `static NbVal init_<mangled>(void)`，模块记录存在全局 `NbVal nb_mod_<mangled>;`（两者用同一个单射变换，见下一条）
- `<mangled>` 必须**单射**，否则 `a/b` 与 `a__b` 会撞成同一个全局。规则：**每个分隔字符自带尾随下划线**——`_` → `_U_` 先做，`/` → `_S_` 后做。于是 `a_b` → `a_U_b`、`std/core/array` → `std_S_core_S_array`。

## 4. 临时变量与标签

**§5 各模板里的 `t0` / `t1` 只是示意，说明"这里有一步计算"。编号规则只有下面这一条，模板里的数字不要照抄。**

| 对象 | 命名 | 分配规则 |
|---|---|---|
| 临时值 | `t0, t1, …` | **后序遍历**表达式树，每个非原子节点分配下一个号 |
| 标签 | `L0, L1, …` | 每需要一个就取下一个号 |
| 块作用域指针 | `cur` | 只有一个，进出块时改它 |
| 本地绑定变量 | `nbx_lv_<fn>_<k>` / `nbx_lb_<block>_<k>` | v3.51：无嵌套 `lmb` 函数的栈上绑定；单射按函数/块 + 槽位序 |
| 模块全局变量 | `nbx_g_<mangled>_<k>` | v3.52：模块顶层 `let`/`var`；mangled 单射 + 槽位序 |
| 实参数组 | `a0, a1, …` | 每次调用一个新号 |

**原子节点不分配临时变量**，内联使用：`Int` `Float` `Str` `Null` 字面量、`Sym`（直接 `nb_slot_get(cur, d, i)`）。

计数器**在一个 C 函数内全局递增，不回收**。这样"第几个临时变量"只取决于源码，不取决于寄存器压力之类的实现细节。

## 5. 各构造的降级

`nb_*` 里凡是对应 runtime 原文的，见 `02` §3。凡是本文新引入的 `nb_scope_*` / `nb_slot_*` / `nb_call` / `nb_match_*` / `nb_iter_*`，都是**编译器与 runtime 的私有契约**，不通过 `c_bind_func` 暴露给 nblang，见 §11。

### 5.1 字面量与符号

```c
t0 = nb_int(42);            /* 整数 */
t0 = nb_float(1.5);         /* float，用 %.17g 字面量 */
t0 = nb_str_ref(&nbx_lit_0);  /* 函数内 static const：见下 */
t0 = nb_null();
/* Sym：不产生语句，直接用 */
```

字符串字面量在函数头声明一次（str 不可变，可以安全共享）：

```c
static NbStr nbx_lit_0 = {(char *)"abc", 3};
```

`nb_str_ref(&s)` 只写 tag 与指针（两次赋值）。**动态构造**的字符串仍走
`nb_str(bytes, len)`（借用字节）或 `nb_str_take`（接管缓冲区）。

### 5.2 块

```c
NScope *save1 = cur;
cur = nb_scope_stack(&nbx_sc_1, save1, nbx_sl_1, <本块槽位数>,
                     nbx_nm_1, nbx_fr_1);   /* 逃逸时用 nb_scope_new */
/* 逐条语句 */
t0 = <最后一条不带分号的表达式的临时变量>;
cur = save1;
```

本块槽位数为 0 时**整段不生成**（§2.0 规则 1），块体直接接在原处。

最后一条语句带 `;` 或块为空时：`t0 = nb_null();`。

**注意**：块的最后一个表达式若是原子（比如 `y`），仍需写 `t0 = nb_slot_get(cur, 0, 0);`，因为块要返回一个临时变量。

### 5.3 绑定与赋值

**槽位在块入口一次性建出**（v3.36 起是静态名字表 + 一次 `memset`），
`let` / `var` 处只赋值：

```c
/* 块入口：名字/冻结位来自 static const 表，槽位一次性 memset 成 tag = -1 */
cur = nb_scope_stack(&nbx_sc_0, cur, nbx_sl_0, 2, nbx_nm_0, nbx_fr_0);

/* let x = e; —— 只赋值 */
<e 的降级，结果在 tN>
nb_slot_set(cur, <depth>, 0, tN);
```

为什么槽位必须在块入口全部建出来：`01` §3.4 要求块内绑定名先全部可见，否则同块内引用后面才声明的名字就没有槽位可指，也就报不出 `uninitialized: x`。

槽位操作的签名：

| 符号 | 签名 | 说明 |
|---|---|---|
| `nb_slot_get` | `NbVal (NScope *from, int64_t depth, int64_t idx)` | 全检查版：下标越界与 `uninitialized` 都 panic |
| `nb_slot_set` | `void (NScope *from, int64_t depth, int64_t idx, NbVal v)` | 全检查版：下标越界、frozen（`immutable: x`）都 panic |
| `nbx_sget` | `NbVal (NScope *from, int64_t depth, int64_t idx)` | **读**：下标由降级器保证，省掉越界检查；`uninitialized` 仍检查 |
| `nbx_sset` | `void (NScope *from, int64_t depth, int64_t idx, NbVal v)` | **写**：下标与 frozen 都省掉（只用于 `var` 槽与槽位首次建立） |

`depth` 是跨越的块数，捕获链也走同一条 `parent` 链。

为什么要分成两套（v3.39）：`let`/`var` 的种类和槽位个数在**编译期**就已知，运行期
再查一遍是纯浪费——一次自举有 1.29 亿次槽位读、0.37 亿次写，越界与 frozen 检查
在这条路径上都是死分支。但两套都必须存在：

- 给 `let` 赋值是**运行期** panic（`01` §9 的 `immutable` 用例），那种位置仍走
  `nb_slot_set`，否则错误会从"运行期 panic"变成"静默写成功"；
- `uninitialized` 是语言语义（同块内先引用后声明），读的检查不能省。

赋值语句：

```c
<e 的降级>
nbx_sset(cur, <depth>, <idx>, tN);   /* 目标是 var 槽 */
nb_slot_set(cur, <depth>, <idx>, tN); /* 目标是 let 槽：运行期 panic */
```

目标不是名字时（`p.f = e` / `a[i] = e`）走 `nb_set_field` / `nb_set_at`，见 §5.13。

`nb_slot_set` 面对未初始化槽位（tag `-1`）时**不做只读检查**——首次写入是合法的，这与"`let` 槽位先建立后赋值"配套。

### 5.4 一元与二元

```c
t2 = nb_add(t0, t1);
t2 = nb_negate(t0);
t2 = nb_not(t0);
```

实参顺序：**左先右后**，各自先降级完再生成这行。

### 5.5 短路

```c
/* a and b */
t2 = <a>;
if (!nb_truth(t2)) goto L0;
t3 = <b>;
t2 = nb_truth(t3) ? nb_int(1) : nb_int(0);
L0:;
```

`or` 对称（条件取反）。`nb_truth` 在非 int 时 panic `condition must be int`。

### 5.6 if

```c
/* if c { a } else { b } */
t3 = <c>;
if (nb_truth(t3)) goto L0;
t2 = <b>;
goto L1;
L0:;
t2 = <a>;
L1:;
```

无 `else` 时，`b` 的位置直接 `t2 = nb_null();`。

### 5.7 while

```c
t0 = nb_null();          /* 结果先初始化：break 会跳过出口，不能靠出口赋值 */
L0:;
t1 = <cond>;
if (!nb_truth(t1)) goto L1;
<body>
goto L0;
L1:;
```

`while` 的值恒为 `null`，但那一次赋值**必须发生在循环之前**，否则 `break` 跳出去时 `t0` 是未初始化的 C 局部变量。

### 5.8 for

```c
t0 = nb_null();                    /* 同 while：先初始化，break 会跳过出口 */
t1 = <iter 表达式>;
t2 = nb_iter_len(t1);
t3 = nb_int(0);
L0:;
if (t3.u.i >= t2.u.i) goto L1;
t4 = nb_iter_at(t1, t3);
NScope *save5 = cur;
cur = nb_scope_stack(&nbx_sc_5, save5, nbx_sl_5, 1,
                     nbx_nm_5, nbx_fr_5);   /* 逃逸时用 nb_scope_new */
nb_slot_set(cur, 0, 0, t4);
<body>
L5:;                               /* continue 跳到这 */
cur = save5;
t3 = nb_add(t3, nb_int(1));
goto L0;
L1:;
L2:;                               /* break 跳到这 */
```

`break` → `goto L2;`，`continue` → `goto L5;`。两个标签都在**函数作用域内唯一**，与循环的 `L0` / `L1` 分开编号。

**注意两处顺序**：结果 `t0` 的初始化在循环之前；`L5`（推进迭代变量）在循环体之后、`goto L0` 之前——`continue` 必须仍然推进迭代变量，否则死循环。

### 5.9 match

降级成 if 链，用 `nb_match_*` 判定，**不调 `==`**：

```c
t2 = <subject>;
if (nb_match_int(t2, 0)) { t0 = "零"; goto L9; }
if (nb_match_str(t2, "done", 4) && nb_truth(<guard>)) { t0 = "结束"; goto L9; }
if (nb_match_null(t2)) { t0 = "空"; goto L9; }
t0 = "其他";            /* _ 分支；没有 _ 时这里是 t0 = nb_null(); */
L9:;
```

判定函数：`nb_match_int` / `nb_match_float` / `nb_match_str` / `nb_match_null`。语义按 `01` §4.3：先比类型再比值，**不走 `nb_eq`**。

`nb_match_float` 用 IEEE 相等，所以 `-0.0` 匹配 `0.0`，而 NaN 永不命中（`nan` 作模式是死分支，写 `_ if v != v -> …` 才抓得到）。`nb_match_str` 按字节比长度再比内容。守卫在判定通过后求值，`nb_truth` 为 0 就继续试下一个分支。

### 5.10 lmb

```c
/* 先降级函数体，得到 fn_k，再在当前位置建闭包 */
t0 = nb_closure_new((void *)fn_3, cur, <arity>);
```

函数体单独降级到 `fn_3`，<k> 按**遇到该 lmb 的顺序**分配（深度优先），所以嵌套闭包是外层先编号。

### 5.11 调用

```c
t5 = <callee>;
...
NbVal a3[2] = { t6, t7 };
t8 = nb_call(t5, a3, 2);
```

- `callee` 先降级，再按**从左到右**降级各实参。
- `a<n>` 的 `<n>` 用同一个 `a` 计数器。
- `nb_call` 负责 arity 检查（`arity: want 2, got 3`）与非函数检查（`not a function`）。

**直接调用（v3.42 / v3.48）**：调用点的 `callee` 解析到一个**由 `let` 直接
绑定的 `c_bind_func`** 时，调用点不经过闭包值，直接调那个 glue：

```c
t8 = nb_c_std_S_core_S_string_g6(NULL, a3, 2);   /* 而不是 nb_call(...) */
```

两种形式：

- **本地名字（v3.42）**：`callee` 是 `Sym`，解析到本作用域 `let f = c_bind_func(...)`。
- **模块导出（v3.48）**：`callee` 是 `mod.f`，其中 `mod` 绑定到 `import("m")`
  （或 `import("m").f(...)` 直接写），且模块 `m` 的 export `f` 是 `let` 直接
  绑定 `c_bind_func`。lower 按依赖顺序记下每个模块的"导出名 → glue"表，后面
  模块的调用点可直接使用。**前提是模块记录不可变**（v3.48：模块记录 shape
  `frozen=1`，写字段运行期 panic `immutable: module record`），所以字段值不可能
  被改写；被局部变量遮蔽的 `mod` 名不满足条件。

条件是三条，缺一不可：`let`（不是 `var`，它可能被改写）、**直接**绑定
`c_bind_func`（别名不再传播）、调用点的 `callee` 就是那个名字/那个模块导出。
闭包本身照旧创建并写进槽位/模块记录——它可能被传出去（`let g = f;`），所以
值必须在。

省掉的是"读记录/槽位里的闭包 → tag 检查 → 间接跳转"这三步；arity 检查
仍在 glue 里做，错误消息与 `nb_call` 完全一致。

### 5.12 record / array

```c
/* 函数内静态形状（v3.43）：字段名/长度/描述符各一份，按字面量出现顺序编号 */
static const char *const nbx_shn_0[] = {"x", "y"};
static const int64_t nbx_shk_0[] = {1, 1};
static const NbShape nbx_shd_0 = {2, nbx_shn_0, nbx_shk_0, 0};

<各字段值的降级>
t0 = nb_rec_new_shape(&nbx_shd_0);
nb_rec_put(t0, 0, t1);
nb_rec_put(t0, 1, t2);
```

字段名不再逐条发 `nb_rec_key`：它们已经在前面的静态描述符里。值仍然先降级
（保证左到右求值），再 `new_shape`，再逐个 `nb_rec_put`。模块记录同理
（导出名单就是 shape），`init` 里只发 `nb_rec_new_shape` + `nb_rec_put`。

```c
t0 = nb_arr_new(3);
nb_arr_put(t0, 0, t1);
nb_arr_put(t0, 1, t2);
nb_arr_put(t0, 2, t3);
```

先 `new` 再逐个填，这样 `[f(), g()]` 的求值顺序天然是左到右。

### 5.13 索引与成员

```c
t2 = nb_at(t0, t1);                 /* 读 */
nb_set_at(t0, t1, t2);              /* 写 */
t1 = nb_field(t0, "x", 1);          /* 读 */
nb_set_field(t0, "x", 1, t1);       /* 写，键不存在即 panic */
```

**键永远是编译期常量，以 `(const char*, int64_t)` 直接传**——不构造 `NbVal`。这条决定了 runtime 的字段类签名，也决定了 `std/core/record` 的三个绑定必须用 `str` 角色（`02` §3 有说明）。

注意：语法里的 `a[i]` / `p.x` **直接**降级成 `nb_at` / `nb_field`，与 `std/core/array` 导出的 `at`、`field` 是同一个符号的两条入口。数据结构的访问不该经过模块记录绕一圈。

**模块字段定址（v3.39）**：`recv` 若是"某个模块的记录"，字段下标在编译期就是常量——
模块记录由 `init` 按 `export` 的顺序（即 shape 的字段顺序）逐个 `nb_rec_put`
建立，所以第 `k` 个 export 就是第 `k` 个字段。降级器因此发射：

```c
t1 = nbx_rec_at(t0, 3);   /* 而不是 nb_field(t0, "at", 2) + 线性查找 */
```

判定条件（`lower` 的 `__module_of`）：

- `import("m").f` —— 接收者就是 `Import`；
- `let m = import("m"); … m.f` —— 绑定项记着 `imp`，且必须是 `let`（`var` 可能被改写，
  那样下标就不再成立）；`imp` 只记**直接**绑定 `import(...)` 的情况，别名链不再传播。

`exports` 顺序由 `lower(order, …)` 跨模块共享的 `export_index` 提供（依赖在前，所以
被导入模块一定已经降级过）。找不到（理论上不可能）就走 `diag.panic`，不静默退回。

`nbx_rec_at` 仍然检查 tag 与下标上界（越界 panic `no such field:`，与按名查找一致），
因为模块记录的字段个数是**另一个模块**的决定，不该由使用者假设。剩下的开销只有一次
tag 比较和一次 load，而按名查找要比较 `klen`、指针、必要时 `memcmp` 整串。

**已知形状的本地记录定址（v3.49）**：`let r = record[...]` 的字段顺序在构造期
就确定（record 的 shape 构造后不可变），`let a = r` 这类别名继承同一 shape。
对这类不可改写的 `let` 绑定，字段读取同样降级成 `nbx_rec_at(r_val, k)`；`var`
不追踪（可能被赋成别的 shape），找不到字段名时退回 `nb_field_c` 按名查找。字段
赋值仍走 `nb_set_field_c`（写路径还会检查 `frozen`，见 §5.12 与 `01`）。

**类型推断字段定址（v3.54，T3）**：类型推断（`11-types.md`）在字段访问的接收者
类型解析为具体 `rec` shape 时，记录该节点字段在 shape 中的下标（key 为
`模块名:行:列`，存在 `summary.field_types` map）；lower 的 Field 分支先查该表，
命中时同样发射 `nbx_rec_at(recv, k)`。module 字段与 v3.49 形状表仍优先于它；未
命中保持 `nb_field_c`。

**非逃逸 record 字面量栈分配（v3.64，T3）**：localized 函数里顶层
`let r = record[...]` 且 `r` 的全部 Sym 使用都只作为 Field 的 receiver
（`__scan_escape`/`__name_escapes` 通用 AST 遍历，出现任何传参/赋值/返回/
容器/调用等使用即判逃逸）时，`r` 用 C 栈上的 `NbRec` + `NbVal[N]` 存放：
函数开头声明结构，构造点写 shape/vals 并逐个字段赋值，再把 `NbVal` 绑定
指向该栈结构（`nbx_rec_val(&r_r)`）；不分配 arena 内存。逃逸或 `var`
仍走 `nb_rec_new_shape_u` 堆分配。

**记录/数组字面量内联写入（v3.62）**：字面量刚 `nb_rec_new_shape`/`nb_arr_new`
创建、下标编译期保证在范围内，字段/元素写入发射 inline 的
`nbx_rec_put_u`/`nbx_arr_put_u`（直接写 `vals[i]`/`items[i]`），省掉外部
`nb_rec_put`/`nb_arr_put` 调用与检查；模块初始化建导出记录同样改用
`nbx_rec_put_u`。v3.63 起构造器改用无预填变体 `nb_rec_new_shape_u`/
`nb_arr_new_u`（所有元素随后都会被覆盖），省掉先写一遍 null 的扫描。

**静态字段写（v3.62，T3）**：类型推断的 `Assign` Field 分支在接收者为
具体 `rec` shape 时也按 `模块:行:列` 记录字段下标（未绑定 receiver 记入
`pending_fields`）；lower 命中时发射 `nbx_rec_set_at(recv, k, val)`（校验
rec tag、下标、frozen 后直接写 `vals[k]`），未命中仍走 `nb_set_field_c`。
读路径的 `nb_len`/`nb_to_int` 原语直调在类型化表达式里返回裸 int
（`nbx_len_i`/`nbx_to_int_i`），让 `i < array.len(xs)` 等循环条件完全脱离
boxed 比较。

**模块顶层函数直调（v3.55）**：模块顶层 `let f = lmb (...) { ... }` 的函数编号在
该绑定项上记录（`Entry.fn_id`），导出表同时收集 `export_fn`。调用点若 callee 是
同一模块的这类符号，或 `m.f` 指向某个模块导出的这类函数，直接发射
`fn_<id>(NULL, aN, argc)`（IR 仍是 `dcall`），跳过模块字段取值与 `nb_call` 的
闭包 tag/arity 检查。安全性依据：v3.52 之后模块顶层绑定全部是文件级 C 全局，
函数体不通过 env 读模块槽位，因此顶层闭包的 env 参数可为 `NULL`；只对模块顶层
`let = lmb` 生效，局部 lmb（可能捕获外层局部）与 `var`（可能被改写）仍走
`nb_call`。v3.58 起 `Entry.fn_ref` 还传播 `let g = f` / `let g = m.f` 这类
`let` 别名（目标仍是模块顶层导出函数时），别名调用同样直调。

**去装箱第一步（v3.59，T3）**：无嵌套 `lmb` 的函数（localized）里，顶层
`let`/`var` 的初始化式若是整数字面量或浮点字面量，`Entry.unbox` 记为 1/2，
C 声明改用 `int64_t`/`double`（而非 `NbVal`），读写按裸 C 类型进行。lower
的表达式求值增加带 `ty` 的值：`ty=1` 为 `int64_t`、`ty=2` 为 `double`；
`Int`/`Float` 字面量、已去装箱的 `Sym`、整数 `+ - *`、整数比较（含与 boxed
值比较的 `nbx_cmp_ib`）、一元 `-` 可保持裸类型；其余需要 `NbVal` 的上下文由
`__box_value` 包回 `nb_int`/`nb_float`，写入去装箱绑定用 `nbx_unbox_i`/
`nbx_unbox_f` 转换。`if`/`while` 条件若为裸 int 直接用 C 值判真。未初始化读
仍发射 `nbx_lget_i(..., 0, name)` 以保留 `uninitialized` panic。当前限制：
仅函数顶层字面量初始化的局部量；形参、返回值、跨函数去装箱仍保持 boxed。

**c_bind 原语直调（v3.60，T3）**：lower 在 `Entry.cb_sym`/`export_sym` 记录
`c_bind_func` 的原语符号（仅全部参数角色为 `value` 且返回 `value`，以及
`nb_set_at`）；`__direct_glue` 之外的调用点若符号/实参个数匹配已知原语表
（`nb_len/nb_at/nb_filled/nb_arr_grow/nb_slice/nb_keys/nb_join/nb_join_n/
nb_character/nb_from_bytes/nb_parse_float/nb_to_string_float/nb_type_of/
nb_to_float/nb_to_int/nb_file_exists/nb_read_fd/nb_isatty/nb_environment/
nb_arguments/nb_set_at`），直接发射 `result = nb_at(a, b);` 等 C 调用，
绕过 glue 包装与 `aN[]` 实参数组；`nb_at`/`nb_set_at` 下标参数为裸 int 时
改用 `nbx_at_i`/`nbx_set_at_i`。arity 不匹配仍走原 glue 以保留 `arity:`
panic 行为。

**去装箱范围扩展与 std 私有原语（v3.61，T3）**：
- localized 函数顶层局部量的类型不再只看字面量，`__simple_expr_ty` 还识别
  已去装箱局部 Sym、裸算术/一元负/比较/逻辑，以及已知返回 int/float 的原语
  直调（`nb_len`→int、`nb_to_int`→int、`nb_to_float`/`nb_parse_float`→float）；
  编译器自编译中裸 int 局部量从 168 增至 215。
- `vec.to_array` 改为私有 runtime 原语 `nb_vec_to_arr(blocks, size)`，C 中
  一次循环拷贝，替代 nblang 双层索引循环。
- `string.format` 增加私有原语 `nb_format_ok(tpl, argc)` +
  `nb_format_fast(tpl, str_args, argc)`：模板结构/占位符数合法时先
  `to_string` 实参，再由 C 一次扫描拷贝生成结果；非法模板仍走原 nblang
  慢路径以保留原 panic 文本与位置（`panic_format.err` 行号随 format 源码
  行数更新为 300）。新增原语均加入 `__builtin_arity` 以走原语直调。

## 6. panic 位置插桩

`01` §9 要求 panic 带 `文件:行:列`。做法：位置变量由 runtime 持有，每条语句一行写它。

```c
/* runtime 里定义，这里只声明 */
extern NbHere nb_here;

/* 每条语句之前 */
nb_set_here(2, 17, 5);
```

### 6.1 两种构建模式

| 模式 | 开关 | 插桩 |
|---|---|---|
| **debug**（默认） | 无 | 每条语句一行 `nb_set_here` |
| **release** | `nblc --release` | **完全不生成** `nb_set_here` |

release 模式下 `nb_here` 保持初值（`line == 0`），于是 panic 自动落到 `01` §9.1 的降级形式：

```
panic: <msg>
```

**没有新增语义**——降级规则本来就写在 `01` §9.1，release 只是不去写那个位置。省掉的是每条语句 3 次 store，编译器本体里那是几十万条语句。

两条约束：

- **不同模式的产物不可比。** fixpoint 只在同一模式下比；`--release` 的链路要单独验。
- release 下 **panic 的位置信息消失，消息主体不变**。测试基线要按模式选，别混。

### 6.2 其余规则

- **`nb_here` 定义在 runtime（`nbrt.o`）里**，不是 `static` 放在生成的 C 里——runtime 是独立编译的，生成代码只是使用者。
- 用 `nb_set_here(f, l, c)` 而不是逐个字段赋值：一行一语句的规则要成立，而且这样不依赖 `NbHere` 的字段布局与 runtime 内部一致。
- **每条语句一条**，不多不少。"语句"= 块里的每个 `statement`，包括模块顶层。
- 表达式内部**不插桩**——所以 `a[f(x)]` 崩了，报的是那条语句的位置。
- `nb_here.file` 是 `file_id`；`file_id` 按**扫描期深度优先发现的顺序**从 0 分配（`04` §1）。运行时的文件表存的是**模块名**，所以 `panic:` 那行打出来的是 `parse/expr` 这种名字，不是路径。
- panic 输出 `panic: <file>:<line>:<col>: <msg>`，退 2。

## 7. 启动序列

```c
int main(int argc, char **argv) {
    nb_startup(argc, argv);
    init_lexer();
    init_ast();
    ...
    nb_call(nb_field(nb_mod_main, "main", 4), NULL, 0);
    return 0;
}
```

模块记录的全局由各 `init_<mangled>` 自己赋值，不要在这里接成局部变量——没人用，`-Wall` 会报 unused。

- 初始化顺序 = 从入口出发、按 `import` 在源码中出现的顺序做深度优先，**后序**输出（依赖在前）。
- 每个模块只初始化一次，即使被多个模块 import。
- `import("m")` 降级为对 `nb_mod_<mangled>` 的引用——模块记录是静态值；它的
  `NbShape` 最后一个字段 `frozen=1`（v3.48），写字段会 panic `immutable: module record`。
- 退出码：`main` 正常返回即 0；运行期 panic 由 runtime 直接 `_Exit(2)`，不经过任何 C 层包装。
- **写 stdout 不缓冲**：`nb_write_fd` 直接 `write(2)`。省掉 flush 就省掉"两份实现缓冲策略不同"这一类 diff。

## 8. C 文本格式

这一节全是"为了逐字节相同"，没有美学成分。

| 项 | 规定 |
|---|---|
| 缩进 | 4 空格，不用 tab |
| 换行 | `\n`，不用 `\r\n` |
| 行宽 | 不折行，多长都一行 |
| 空行 | 顶层声明之间一个空行；函数体内不空行 |
| 顶层声明顺序 | 先 `#include`，再**原样嵌入** runtime 声明与内联定义块（来源 `runtime/nbrt.h`，编译器逐字节读取），再 `nb_mod_*` 全局，再按 §3 的编号顺序排的 `fn_*` 与 `init_*`，最后 `main` |
| `#include` 顺序 | 所有可达模块的 `c_header` 取并集：按**模块初始化顺序**（§7）遍历，模块内按源码出现顺序，去重保留首次出现 |
| `.libs` 顺序 | 同上规则，对 `c_link` 取并集 |
| 局部声明 | 函数开口处**一次性**声明本次用到的所有 `t*`、`a*`（标签不需要声明），顺序按编号 |
| 注释 | 产物里不写注释 |
| 版本串 | **产物里不出现编译器版本** |

那份 runtime 声明块由编译器**原样嵌入**：读 `runtime/nbrt.h`，逐字节拷进产物，不手写任何原型。理由：原型的形参类型一旦和 runtime 实际定义漂移，要等到链接期或运行期才会炸，而两份实现各写一份必然漂移。**声明只有一处真相，就是 `runtime/nbrt.h`。**

**`nb_panic_msg` / `nb_panic_fmt` 必须声明 `noreturn` + `cold`**（v3.39）：少了它，
编译器必须假设 panic 之后还继续执行，`nbx_want_num` / `nbx_rec` / `nb_slot_get`
这些带 panic 分支的小函数就永远内联不进去（v3.38 的 profile 里 1.29 亿次
`nb_slot_get` 全是真函数调用）。头文件里只用 `NBX_NORETURN` / `NBX_COLD` /
`NBX_ALWAYS_INLINE` / `NBX_LIKELY` 这组宏，非 GCC/clang 退化成空。

**热路径的叶子函数写成 `NBX_LEAF`**（v3.40）= `static NBX_UNUSED NBX_ALWAYS_INLINE`。
`static inline` 不够：`-O2` 的内联启发式在"被大量调用"的函数上反而会放弃内联
（代码体积涨、指令缓存压力），它选择保留一个 out-of-line 副本。实测把这 13 个
叶子（`nbx_sget` `nbx_sset` `nb_eq` `nb_ne` `nb_lt` `nb_le` `nb_gt` `nb_ge`
`nb_truth` `nb_int` `nbx_is_ref` `nbx_is_num` `nbx_as_double`）改成强制内联，
自编译 0.440 s → 0.313 s（−29%），代价是二进制 +10%。裁决者是 profile，不是直觉。

**热路径的函数可以在这个头文件里写成 `static inline` 定义**（`nb_add` `nb_sub` `nb_lt` `nb_eq` `nb_truth` `nb_at` `nb_set_at` `nb_field` `nb_set_field` `nb_slot_get` `nb_slot_set` `nb_int` 之类）。生成代码仍然只写符号名调用，**产物文本一个字都不变**，所以 fixpoint 不受影响；而不内联时每次运算都要跨目标文件调用一次。

这条和"`09` §11 只规定符号名与语义"是一致的：规范不管它是外部符号还是 `static inline` 定义。

生成器必须自己产出上面这个形状，**不要依赖 `clang-format` 之类的后处理**——那会让"产物"依赖外部工具的版本。

## 9. `-ir` 的文本形式

`-ir` 打印 §5 降级后的语句序列，供快照测试。一行一条，格式：

```
fn_3 @a:12
  t0 = slot_get 0 0
  t1 = int 42
  t2 = add t0 t1
  ret t2
```

- 缩进 2 空格。
- 首行 `fn_<k> @<模块名>:<行>`（**模块名，不是路径**，见 `04` §1），`init_<mangled>` 同理——所以是 `init_std_S_core_S_array` 这种，`@std/core/array:1`。
- 每条语句一行，操作名用 §5 里的短名，不带 `nb_` 前缀；v3.51 的本地绑定仍
  沿用 `slot_get`/`slot_set` 的 IR 短名（运行时无槽位，C 侧是局部变量），
  块入口多一行 `local_reset <name>`。
- 立即数的写法按 `04` §5.1：字符串用带引号的转义形式，浮点用 `%.17g` 并补 `.0`。所以是 `t1 = str "a\nb"`、`t1 = float 1.0`。
- 这个格式**只给人看与比快照**，不参与 fixpoint（fixpoint 比的是 C）。

## 10. 确定性检查单

S1 开工前逐条过。任何一条不满足，fixpoint 会以"很难看出原因"的方式失败。

| # | 检查 |
|---|---|
| 1 | 同一份源码编译两次，C 文本逐字节相同（先证 stage0 自己满足） |
| 2 | 产物里 grep 不到版本号、时间戳、绝对路径、tmp 目录名 |
| 3 | 模块处理顺序由依赖图的后序决定，与文件名、字典遍历顺序无关 |
| 4 | `file_id` 按扫描发现顺序分配，与哈希顺序无关 |
| 5 | 临时变量与标签的编号只依赖源码，不依赖任何"可用性分析" |
| 6 | 所有遍历代码里的容器（`map` / `vec`）都是**插入序**，没有依赖哈希顺序的循环 |
| 7 | 浮点字面量用 `%.17g` 输出，不用 `%g` |
| 8 | 生成的 C 加 `-Wall` 编译无 warning（warning 会让"能不能编"随编译器版本飘） |

第 6 条最容易踩：`std/core/map` 的 `keys` 若按哈希桶顺序返回，两份实现的输出顺序就可能不同。**`keys` 必须按插入序**——这条已在 `02` §3.2 规定，这里再强调一次。

## 11. 私有契约符号汇总

这些符号**不出现在任何 `.mud` 里**，只由生成的 C 调用。它们是编译器和 runtime 之间的接口，改它就是改 ABIdiff 的来源，一改就要重跑全量用例。

| 类别 | 符号 |
|---|---|
| 构造 | `nb_int` `nb_float` `nb_str` `nb_null` |
| 算术 / 位 / 比较 | `nb_add` `nb_sub` `nb_mul` `nb_div` `nb_mod` `nb_negate` `nb_and` `nb_or` `nb_xor` `nb_not_bits` `nb_shl` `nb_shr` `nb_lt` `nb_le` `nb_gt` `nb_ge` `nb_eq` `nb_ne` `nb_is` `nb_in` `nb_not` `nb_truth` |
| 作用域 | `nb_scope_new` `nb_scope_stack` `nb_slot_get` `nb_slot_set` |
| 调用 | `nb_closure_new` `nb_call` `nb_arity` |
| 数据 | `nb_rec_new_shape` `nb_rec_put` `nb_arr_new` `nb_arr_put` `nb_arr_grow` `nb_at` `nb_set_at` `nb_field` `nb_set_field`（旧接口 `nb_rec_new` `nb_rec_key` 保留兼容旧产物） |
| 迭代 | `nb_iter_len` `nb_iter_at` |
| 匹配 | `nb_match_int` `nb_match_float` `nb_match_str` `nb_match_null` |
| 位置 | `nb_here` `nb_set_here` `nb_panic` `nb_panic_msg` `nb_panic_fmt` |
| 启动 | `nb_startup` |
| FFI glue | `nb_arg_int` `nb_arg_float` `nb_arg_str` `nb_arg_handle` `nb_handle_or_null` `nb_handle_require` `nb_handle_from` `nb_scalar_int` `nb_scalar_float` `nb_scalar_str` `nb_bytes_alloc` `nb_arena_zero` `nb_str_take` `nb_panic_arity` `nb_panic_status`（见 `07` §8.1） |