# stage1 — 自举版 `nblc`（S1）

用 nblang 重写编译器，与 `stage0/`（Python 版）产出**逐字节相同**的 C。

验收判据只有一条（`spec/06-roadmap.md` §2）：

```
A = stage0( stage1 源码 )      # Python 版编译 nblang 版源码
B = A( stage1 源码 )           # nblang 版编译自己
assert A 的产物 == B 的产物     # C 文本逐字节相同
```

## 当前状态：骨架 + 词法

已经能用的部分：

- 命令行解析与退出码（`spec/04-interfaces.md` §8）：`-h` / `-v` /
  `-S` / 用法错误的行为与 stage0 一致；
- 诊断出口 `diag.mud`：error（退 1）/ usage_error（退 2）/ panic（退 2）/
  not_implemented（退 2）/ `-V` 调试消息，全部写 stderr；带错误计数与
  退出前的汇总行（`nblc: 1 error`），成批报错用 `report`/`report_at`；
- 入口模块名 `modules.entry_module_name`：清洗过的 basename（`04` §1）；
- **词法 `lexer.mud`**：`-tokens` 与 stage0 逐字节一致（输出 + stderr +
  退出码），已覆盖全部语料与 400 组随机字节串；
- 输出路径 `write_c`：给了 `-o` 写文件，否则写 stdout；
- 模块划分与依赖方向（`spec/03-project.md` §5、§11）。

还没实现的部分（走到就报 `nblc: error: stage1 <模块> (<函数>) is not
implemented yet` 并退 2）：

| 阶段 | 文件 | 对应 stage0 |
|---|---|---|
| 模块扫描 / 排序 | `modules.mud` | `stage0/modules.py` |
| 语法分析 / `-ast` | `parser.mud` | `stage0/parser.py` |
| 降级 | `lower.mud` | `stage0/lower.py` |
| C 生成 | `emit_c.mud` | `stage0/emit_c.py` |

`-ast` / `-c` / `-deps` / `-ir` / 默认编译都会停在第一个未实现阶段。
`-tokens` 已经完整可用。

## 怎么验证（差分对比）

`stage1/tests/compare.py` 是 S1 的尺子：把 stage0 与 stage1 对同一份源码的
退出码、stdout、stderr 逐字节比较。

```sh
python stage1/tests/compare.py                  # 全部 flag × 全部语料
python stage1/tests/compare.py --flag=-tokens   # 只比 -tokens
python stage1/tests/compare.py -k std/core      # 只跑路径含 std/core 的
python stage1/tests/compare.py --no-build       # 复用现有 exe，不重编
python stage1/tests/compare.py -f '' -v         # 只比默认 C 输出，失败时全量打印
```

语料是 `tests/{cases,cli,compile_errors,ir}`、`examples/`、`std/`、`stage1/`
里的全部 `.mud`（共 157 个，含反例——诊断文本的差异只有反例能暴露）。
状态分三种：`OK`（一致）、`TODO`（stage1 报"尚未实现"）、`FAIL`（其余）。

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
- 没有 `ast.mud`：节点形状就是 `04` §2 的两张表，等 parser 落地时一起写
  构造函数，避免先发明一层中间表示。
- 没有单独的 linker：`modules.resolve` 就是 `04` §3 的 linker 职责。

## 构建与运行

```sh
# 编译 stage1 骨架（stage0 编译它）
python build.py stage1/nblc.mud -o build/stage1-nblc.exe

# 已经能用的检查
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -v
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -h
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -S   # 退 2
python build.py stage1/nblc.mud -o build/stage1-nblc.exe --run -- -x   # 退 2
```

不经过 `build.py`、只看 stage0 产出的 C：

```sh
python stage0/nblc.py stage1/nblc.mud -I . -o build/stage1-nblc.c
```

## 实现顺序（建议）

每一步都拿 stage0 的同一份输出当对照，不要等全写完再对：

1. **词法**：`lexer.tokenize`，让 `-tokens` 的输出与
   `python stage0/nblc.py file.mud -tokens` 逐字节一致。
2. **语法**：`parser.parse` + `format_ast`，让 `-ast` 快照一致。
3. **模块**：`modules.scan` / `resolve`，让 `-deps` 与 `-c` 的行为、消息一致
   （含 `no entry` / `ambiguous entry` / 环检测）。
4. **降级**：`lower.lower`，按 `09` §5–§7 的形状；先用 `09` §9 的 `-ir`
   文本对照（stage0 已实现 `-ir`）。
5. **生成**：`emit_c.emit`，按 `09` §8 的固定格式，产出逐字节一致。
6. **收尾**：`-o` 不以 `.c` 结尾时的 warning、`<输出>.libs`、完整 `-h` 帮助
   文本、`fs` 错误消息、stderr 着色。

每完成一步，跑一次 `python tests/run.py` 确认 stage0 没被碰坏；S1 的
fixpoint 脚本在 stage1 能自编译之后再补（`stage1/tests/`）。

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
- 版本号与 stage0 同步：`stage1/nblc.mud` 的 `VERSION` 跟 `stage0/util.py`
  的 `VERSION` 走（当前 `0.3.0`）。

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

## TODO

- `-h` 的完整帮助文本（stage0 是 argparse 生成的）；
- `-Ifoo`、`--` 这类 argparse 形式（目前只认 `-I DIR` 两个参数）；
- `-o` 非 `.c` 结尾的 warning、`<输出>.libs` 的写出与清理；
- 读文件失败时的诊断文本（语言层拿不到 `errno`，要对齐 stage0 的
  `cannot read 'x': <原因>`）；
- stderr 着色（`NO_COLOR` / isatty，见 `messages.py` 的 `paint`）；
- `stage1/tests/`：三方差分与 fixpoint 脚本。
