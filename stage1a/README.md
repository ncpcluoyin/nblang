# stage1 — 自举版 `nblc`（S1）

用 nblang 重写编译器，与 `stage0/`（Python 版）产出**逐字节相同**的 C。

验收判据只有一条（`spec/06-roadmap.md` §2）：

```
A = stage0( stage1 源码 )      # Python 版编译 nblang 版源码
B = A( stage1 源码 )           # nblang 版编译自己
assert A 的产物 == B 的产物     # C 文本逐字节相同
```

## 当前状态：S1 完成（fixpoint 通过）

已经能用的部分（全部与 stage0 **逐字节一致**）：

- **命令行**（`spec/04-interfaces.md` §8）：`-h` 全文帮助、`-v`、`-S`、
  `-tokens`/`-ast`/`-deps`/`-c`/`-ir`/`-o`/`-I`/`-deps`/`-V` 的解析与
  退出码；用法错误按 argparse 的形状输出（usage 三行 + `nblc: error: …`，
  `-h` 立即退 0、模式 flag 互斥、`unrecognized arguments: …`、`-Ifoo` /
  `--output=PATH` 连写）；
- **诊断** `diag.mud`：error（退 1）/ usage_error（退 2）/ panic（退 2）/
  internal_error（退 2）/ not_implemented（退 2）/ warning / note / `-V`
  调试。带错误计数与退出前的汇总行（`nblc: 1 error` / `nblc: 2 errors,
  1 warning`）；成批报错用 `report`/`report_at` 再 `finish`；
- **词法** `lexer.mud`：`-tokens` 一致（含整数越界状态、转义、注释、
  行列号）；已覆盖 157 个语料 + 400 组随机字节串；
- **模块扫描/排序** `modules.mud`：入口名清洗（`04` §1）、搜索路径、
  字符串判重键、`duplicate module name` / `cyclic import` / `module not
  found` / export 批量校验、`no entry` / `ambiguous entry`、跨模块
  `has no export`；`-deps` 与 `-c` 一致；
- **语法** `parser.mud`：11 级优先级、全部表达式/语句、`c_bind_*` 七种
  绑定、`export`/`c_header`/`c_link` 消费、重复绑定、整数越界检查、
  `format_ast`；`-ast` 一致，另有 500 组随机 token 流与 800 组
  结构化程序的差分；
- **降级** `lower.mud`：`stage0/lower.py` 的逐函数移植（名字解析
  `(depth, idx)`、块入口一次性建槽（v3.36 起是编译期静态表 + 栈/arena
  作用域，见 09 §2.0）、临时变量/标签/实参数组编号、
  09 §5 全部模板、未使用标签清理、`c_bind_*` 编号、07 §8 的 FFI glue）；
  `-ir` 一致；
- **C 文本装配** `emit_c.mud`：09 §8 的顶层布局、`runtime/nbrt.h` 定位与
  原样嵌入、`.libs` 顺序；默认 C 产物一致。
- **v3.33 构建模式**：`--release`（`09` §6.1 / `04` §8）不生成 panic 位置
  插桩——`lower.mud` 在生成阶段跳过 `nb_set_here`，C 与 `-ir` 同步少掉
  对应行；release 下 panic 退化为 `panic: <msg>`。默认（debug）模式与
  stage0 逐字节一致。

验收数据：

| 检查 | 结果 |
|---|---|
| `compare.py`（169 语料 × 6 种 flag） | 1014 项全 OK，0 FAIL（参考端默认 stage0；冻结后用 `--ref build/old/nblc`） |
| `fixpoint.py --skip-three-way` | c0 = c1 = c2 = **1,326,292 字节**逐字节相同 |
| `fixpoint.py`（三方差分） | 一致（参考 / A / B） |
| `python tests/run.py`（回归） | 140 passed, 0 skipped, 0 failed（`--nblc` 可指向任意编译器） |
| `-o` + `.libs` 对比 | C 与 `.libs` 均与 stage0 相同 |
| stage1 产出的 C 编译运行 | hello / fib / math_demo / arith 均正确 |
| `release.py --full` | 文本/行为/release 自举全过（release C = debug 去插桩行） |
| `fixpoint.py --release` | release 链：A --release 与 A_rel --release 产物一致 |
| `bootstrap.py` | stage0→stage1→stage1（release）自举；B2 fixpoint、模式无关性、性能对比 |
| 自编译速度（v3.36） | **stage1 467 ms / stage0 678 ms**（同输入，1.45× 快） |

## 怎么验证（差分对比）

`stage1/tests/compare.py` 是 S1 的尺子：把 stage0 与 stage1 对同一份源码的
退出码、stdout、stderr 逐字节比较。

```sh
python stage1/tests/compare.py                  # 全部 flag × 全部语料
python stage1/tests/compare.py --flag=-tokens   # 只比 -tokens
python stage1/tests/compare.py -k std/core      # 只跑路径含 std/core 的
python stage1/tests/compare.py --no-build       # 复用现有 exe，不重编
python stage1/tests/compare.py --flag=-ir       # 只比 -ir
python stage1/tests/compare.py -f '' -v         # 只比默认 C 输出，失败时全量打印
```

语料是 `tests/{cases,cli,compile_errors,ir}`、`examples/`、`std/`、`stage1/`
里的全部 `.mud`（共 157 个，含反例——诊断文本的差异只有反例能暴露）。
状态分三种：`OK`（一致）、`TODO`（stage1 报"尚未实现"）、`FAIL`（其余）。

fixpoint 本身（`spec/06-roadmap.md` §2）用另一个脚本：

```sh
python stage1/tests/fixpoint.py                  # c0==c1==c2 + 三方差分
python stage1/tests/fixpoint.py --skip-three-way # 只验 fixpoint
python stage1/tests/fixpoint.py -k tests/cases   # 三方差分只跑部分语料
python stage1/tests/fixpoint.py --release        # release 链（stage0 无此开关）
```

`--release`（v3.33）单独验：不同模式的产物不可比，所以它不看 stage0，只看
"同一份源码两种模式的差"与"release 自举"：

```sh
python stage1/tests/release.py                   # C/IR 去插桩 + 行为一致
python stage1/tests/release.py --full            # 加 release 自举与模式无关性
```

它做四件事：stage0 编译 stage1 得 c0 → 用 c0 编出 A → A 编译 stage1 得 c1
（比 c0/c1）→ 用 c1 编出 B、B 再编译 stage1 得 c2（比 c1/c2，确认自举已
稳定）→ 对语料做三方差分（参考 stage0 / A / B 的 stdout+退出码一致）。

## 文件与依赖

```
stage1/
├── nblc.mud      入口：命令行、按 flag 分发、流水线装配、写输出
├── diag.mud      诊断消息与退出（error / usage_error / panic / not_implemented）
├── lexer.mud     词法：token 形状与 tokenize
├── modules.mud   模块扫描 scan + 依赖排序 resolve
├── parser.mud    递归下降：parse + format_ast
├── lower.mud     AST → 降级结果（09 §5 决定生成什么）
└── emit_c.mud    降级结果 → C 文本（09 §8 只做格式化）
```

依赖方向（`03` §5，不许反向）：

```
nblc → modules → lexer → diag
  ↓      ↓         ↓
  └──→ parser ─────┘
  └──→ lower → emit_c
```

- `import("std/core/io")` 这类模块名靠搜索路径解析；`std/` 在仓库根目录，
  `build.py` 会自动加 `-I <仓库根>`。
- `stage1/` 里的模块互相用短名 import（如 `import("diag")`），因为入口文件
  所在目录就是搜索路径的第一站。
- 没有 `ast.mud`：节点形状就是 `04` §2 的两张表；构造函数放在 parser.mud
  里，避免先发明一层中间表示。
- 没有单独的 linker：`modules.resolve` 就是 `04` §3 的 linker 职责。

## 构建与运行

```sh
# 用 stage0 编译 stage1 自己
python build.py stage1/nblc.mud -o build/stage1-nblc.exe

# 用 stage1 自己编译（build.py 默认用 stage0，--nblc 指定 stage1）
python build.py examples/hello.mud --nblc build/stage1-nblc.exe --run
python build.py examples/hello.mud --nblc build/stage1-nblc.exe --release --run

# 已经能用的检查
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -v
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -h
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -S   # 退 2
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -x   # 退 2
```

### 自举版（`bootstrap.py`，v3.33 起）

`build.py` 用 stage0 编 stage1，产物一定是 debug（stage0 不认识 `--release`）。
要"用 stage1 编出更好的 stage1"，走 `bootstrap.py`：

```sh
python bootstrap.py                      # 默认：B1 为最终自举版（release）
python bootstrap.py -o build/nblc.exe    # 指定最终产物
python bootstrap.py --iterations 3       # 多自举一轮
python bootstrap.py --debug              # 自举版也用 debug 构建
```

脚本执行 `stage0 → stage1 → stage1`：B0 是引导编译器，B1/B2 是自举版；逐轮
比 C 文本（release 链 fixpoint）、检查默认模式产物与 stage0 一致（构建模式
不影响生成结果），最后打印 B0 与自举版的耗时/体积。自举版默认落在
`build/bootstrap/nblc(.exe)`。

不经过 `build.py`、只看 stage0 产出的 C：

```sh
python stage0/nblc.py stage1/nblc.mud -I . -o build/stage1-nblc.c
```

## 实现顺序（实际走的顺序）

每一步都拿 stage0 的同一份输出当对照，不等全写完再对：

1. ✅ **词法**：`lexer.tokenize` → `-tokens` 逐字节一致。
2. ✅ **语法**：`parser.parse` + `format_ast` → `-ast` 一致。
3. ✅ **模块**：`modules.scan` / `resolve` / `require_entry` / `validate`
   → `-deps` 与 `-c`（含 `no entry` / `ambiguous entry` / 环检测）一致。
4. ✅ **降级**：`lower.lower`，按 `09` §5–§7；用 `-ir` 文本对照。
5. ✅ **生成**：`emit_c.generate_c`，按 `09` §8 的固定格式。
6. ✅ **命令行收尾**：argparse 形状的用法错误、完整 `-h`、`.libs`、
   `-o` 非 `.c` 警告、stdout 模式的 c_link note。
7. ✅ **验收**：`stage1/tests/fixpoint.py`（c0 == c1 == c2 + 三方差分）。

v3.33 的四条（S1 自举之后放开性能）：

8. ✅ **`static inline`**：`runtime/nbrt.h` 的嵌入块从"声明"变成"声明+内联
   定义"，默认模式的生成语句不变。
9. ✅ **`NbRec.hint`**：`runtime/nbrt.h` 的 `NbRec` 加缓存字段，`nb_field` /
   `nb_set_field` 先试 `f[hint]`。
10. ✅ **拆 `nbrt`**：五个 `.c` + `libnbrt.a`，`build.py` / 测试脚本跟着改。
11. ✅ **`--release`**：`nb_set_here` 插桩在生成阶段跳过；`release.py` 与
   `fixpoint.py --release` 单独验，默认链路不变。

每完成一步，跑一次 `python tests/run.py` 确认 stage0 没被碰坏。

## 契约

- **阶段顺序固定**（`04` §3）：scan →（逐模块）read/tokenize/parse →
  resolve → lower → emit → 写输出。
- **函数签名**按 `04` §3；**命令行**按 `04` §8；**退出码**按 `01` §12
  （0 成功 / 1 源码错误 / 2 用法错误）。
- **`nblc` 不调用任何外部程序**：`cc` 由 `build.py` 或 Makefile 调
  （`04` §3、`06` §S0）。
- **只使用 `05-bootstrap.md` §一 表内的能力**。缺能力先改规范，不许在编译器
  里加特例（`05` §五）。
- **C 产物确定性**（`09` §8）：只用 `\n`，无注释、版本号、时间戳、绝对路径；
  `tests/run.py` 的 `static/deterministic` 检查的就是这条。
- 版本号与 stage0 同步：`stage1/util.mud` 的 `VERSION` 跟 `stage0/util.py`
  的 `VERSION` 走（当前 `0.3.0`），`nblc -v` 的 stdout 因此逐字节相同。

## 与 stage0 的对照点

| 关注点 | stage0 | stage1 |
|---|---|---|
| 命令行 / 退出码 | `stage0/nblc.py` | `stage1/nblc.mud` |
| 消息与退出 | `stage0/messages.py` | `stage1/diag.mud` |
| token / `-tokens` | `stage0/lexer.py` | `stage1/lexer.mud` |
| 模块扫描 / `-deps` | `stage0/modules.py` | `stage1/modules.mud` |
| AST / `-ast` | `stage0/parser.py` | `stage1/parser.mud` |
| 降级 / `-ir` | `stage0/lower.py` | `stage1/lower.mud` |
| C 文本 | `stage0/emit_c.py` | `stage1/emit_c.mud` |
| runtime 头读取 | `stage0/runtime_h.py` | `stage1/emit_c.mud` 内部 |

## 设计决定（stage1 特有）

`09`/`04` 没写死、但 stage1 必须自己选的地方，都记在这里：

- **token 多一个 `big` 字段**：stage0 用 Python 任意精度 int 收数字，越界
  留到 parser 报；nblang 的 int 是 64 位。所以 lexer 用 `big` 记三种状态
  （0 正常 / 1 正好 2^63 / 2 已越界），parser 在整棵 AST 上统一报
  `integer literal out of range`。`-tokens` 输出因此不受影响。
- **`runtime/nbrt.h` 怎么找**：stage0 按 `runtime_h.py` 自身位置找；stage1
  是可执行文件，没有 `__file__`。按模块搜索路径依次试
  `<dir>/runtime/nbrt.h`，最后试 cwd 的 `runtime/nbrt.h`。`-I 仓库根`
  （`build.py` 与测试都这么传）能命中。
- **`-h` 文本**：原样抄 stage0 的 argparse 输出（连 "stage0" 字样），保证
  两个实现的 `-h` 逐字节相同；到 S2 删 stage0 时再改文案。
- **`.libs` 清理路径**：stage0 在 links 为空时删旧 `.libs`，语言层没有删
  文件的原语；links 恒含 `nbrt`（非空），所以永远走不到。
- **`--release` 的插桩点**：跳过发生在 `lower.mud` 的 `__emit_here`（C 与
  `-ir` 同时不生成），不是"生成后再删"；因为 release 与 debug 的产物本就
  不可比（`04` §8），这样做最简单也最不会漂。
- **runtime 的物理划分**：`runtime/` 拆成 `nbrt_core/value/data/io/ffi.c`
  五个编译单元 + `libnbrt.a`（`02` §3 v3.33）。热路径函数写在 `nbrt.h`
  里做 `static inline`（`09` §8），所以**嵌入块变大**——默认模式的生成语句
  不变，但 C 文本比 v3.32 多出内联定义；stage0/stage1 仍逐字节一致。
- **`NbRec.hint`**：纯缓存（`09` §1），初值 0，`nb_field`/`nb_set_field`
  先试 `f[hint]`；字段集构造后不变，所以命中判断就是 key 匹配，不改变
  `keys` 插入序与任何错误行为。

## 已知差异（都不影响 fixpoint 与现有测试）

这些是 S1 里"语言层确实拿不到"的信息，或只影响病态输入；登记在这里，不当
成偷偷放的例外：

- **读文件失败的原因**：stage0 有 `strerror(errno)`，nblang 没有 errno，
  `cannot read 'x': <原因>` 只剩主干；
- **stderr 着色**：stage0 在 stderr 是终端且未设 `NO_COLOR` 时给级别上色，
  stage1 还没实现（快照都重定向，不影响比对）；
- **`-h` 文本**：stage1 多了 `--release`（stage0 冻结、没有这个开关），
  所以帮助文本不再与 stage0 逐字节相同；这是 v3.33 唯一一处有意的 CLI
  文本差异；
- **非法 UTF-8 的模块名**：stage0 用 `decode(utf-8, replace)` 打替换字符，
  stage1 按原始字节走；
- **`NBLANG_PATH` 分隔符**：规范要求 `:` 分隔，Windows 同时认 `;`；
  stage0 在 Windows 上只按 `;` 切（POSIX 上两者一致）；
- **panic 里的 `%r`**：stage0 用 Python repr 打印节点/参数，nblang 没有
  repr，只保留消息主干。这些分支都是编译器自身不变量，正常语料走不到。
