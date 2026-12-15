# 实现接口（冻结 v3.33）

Python 阶段与 nblang 自举阶段必须遵守同一组接口，否则两个实现对不上。

## 1. token

```c
typedef enum { TK_INT, TK_FLOAT, TK_STR, TK_IDENT, TK_OP, TK_PUNCT, TK_EOF } TokenKind;

typedef struct Token {
    TokenKind kind;
    int       file_id;      /* 0 = 入口文件；被 import 的模块按需分配 */
    int       line, col;    /* 1 起，col 以字节计 */
    char     *loc;          /* 指向源码缓冲区，不拷贝 */
    int       len;
    long      val;          /* INT 的值 */
    double    fval;         /* FLOAT 的值 */
    Token    *next;
} Token;
```

- `TK_OP`：`+ - * / % & | ^ ~ << >> < <= > >= == !=`
- `TK_PUNCT`：`( ) [ ] { } , ; . : -> =`
- `TK_IDENT`：标识符；是否关键字由文字查表决定，不单独设 kind。
- **没有 NEWLINE**：换行只是空白。

`file_id` 从第一天就要有。文件表：`file_id -> 模块名`，用于报错与 `-deps` 显示。判重发生在分配 `file_id` **之前**，用的是字符串键（`08` §1），不是 `file_id`。

**文件表里存的是模块名，不是路径。** 这条是硬规定：

- 入口模块名 = 命令行文件名的 **basename**（丢掉目录部分与 `.mud` 后缀），再清洗成合法模块名：非 `[a-zA-Z0-9_]` 的字符换成 `_`；首字符是数字则前置 `_`；清洗后为空则用 `entry`。

  例：`nblc dir/main.mud` → `main`；`nblc D:/x/foo-bar.mud` → `foo_bar`；`nblc ./2pass.mud` → `_2pass`。

  用 basename 而不是整个路径，是为了让**绝对路径永远进不了产物和 stderr**（`09` §10 第 2 条）；清洗是为了让它同时是合法的 C 标识符（`09` §3 的 `<mangled>`）。
- 其余模块名就是 `import("…")` 里写的那个字符串。
- **诊断、panic 位置、`-deps` 一律只显示模块名**，绝不显示解析出的绝对路径或 cwd 相对路径。

理由：cwd 相对路径会让同一份源码在不同目录下报出不同的 stderr，基线没法比；而要抹平它就得引入 `getcwd` / `normcase` / `abspath`，语言里全都没有。用模块名一次解决，而且它对用户更有意义——报错说 `parse/expr` 比说 `../../lib/parse/expr.mud` 清楚。

## 2. AST

### 2.1 表达式

| k | 字段 | 源码形态 |
|---|---|---|
| `Int` | `val` | `42` |
| `Float` | `val` | `1.5` |
| `Str` | `val` | `"…"` |
| `Null` | — | `null` |
| `Sym` | `name` | `x` |
| `Call` | `callee`, `args` | `f(a, b)` / `g[0](1)` |
| `Index` | `recv`, `index` | `a[0]` |
| `Field` | `recv`, `name` | `p.x` |
| `Unary` | `op`, `x` | `-x` `~x` `not x` |
| `Binary` | `op`, `l`, `r` | `a + b` |
| `Logical` | `op`, `l`, `r` | `a and b` / `a or b`（真短路） |
| `Compare` | `op`, `l`, `r` | `a < b` / `a == b` / `a is b` / `a in b` |
| `Block` | `body: [stmt]` | `{ … }` |
| `If` | `cond`, `then`, `els` | `els` 为 `None` 表示无 else |
| `While` | `cond`, `body` | |
| `For` | `mode: let/var`, `name: Sym`, `iter`, `body` | |
| `Match` | `subject`, `arms: [(pattern, guard, expr)]` | 模式为 `Int`/`Float`/`Str`/`Null`/`Wild`；**不引入名字** |
| `Lambda` | `params: [(mode, Sym)]`, `body: Block`（stage1 内部附 `has_lmb: 0/1`，见 `09` §2.0） | `lmb (let p, var q) { … }` |
| `Record` | `pairs: [(name, expr)]` | `record[ x: 1 ]` |
| `Array` | `elements: [expr]` | `[1, 2, 3]` |
| `BindFunc` | `symbol: Str`, `params: [role]`, `ret: role` | `c_bind_func("…", [...], …)` |
| `BindValue` | `symbol: Str`, `ret: role` | `c_bind_value("…", …)` |
| `Import` | `module: Str` | `import("std/core/io")`，只出现在顶层 `Let` 的 `value` 里 |

### 2.2 语句

| k | 字段 |
|---|---|
| `Let` | `name: Sym`, `value` |
| `Var` | `name: Sym`, `value` |
| `Assign` | `target: Sym \| Field \| Index`, `value` |
| `Return` | `value`（可 `None`） |
| `Break` / `Continue` | — |
| `ExprStmt` | `expr`（带 `;`，值丢弃） |

`ExprStmt` 与"块尾表达式"的区别是**有没有分号**：块尾那个不是 `ExprStmt`，它就是块的值。

`export` / `c_header` / `c_link` 不出现在 AST 里：扫描期就消费掉（§4）。

`import` 是**表达式节点**，但位置受限：只允许作为顶层 `Let` 的 `value`。扫描期只需匹配 `Let(name, Import(module))` 这一种形状，不必进入任何函数体。

每个节点额外带 `line` / `col`。

模块对象：`{"file": "a.mud", "statements": [node…]}`。

## 3. 模块函数签名

```python
lexer.tokenize(text: str, filename: str) -> list[Token]
modules.scan(entry: str, search_path: list[str]) -> dict   # 模块摘要图，见 08-modules §5
parser.parse(tokens: list[Token], filename: str) -> dict   # 单个模块的 AST
linker.resolve(graph: dict, entry: str) -> list[dict]      # 按依赖顺序排好的模块列表
lower.lower(ast: dict, ctx) -> fn_list                     # AST → 降级后的函数序列，见 09
emit_c.emit(fns: fn_list, mods: list[dict]) -> str         # 降级结果 → C 文本
```

阶段顺序固定：`scan →（逐模块）read / tokenize / parse → resolve → lower → emit → 写输出`。

`lower` 与 `emit_c` 的分界就是 `09-lowering.md` 的 §5 与 §8：前者决定"生成什么语句、临时变量怎么编号"，后者只负责"按固定格式把这些语句写成 C"，不做任何决定。

`scan` 只读各模块顶层、不解析函数体，并在这步完成模块缺失、`export` 校验、环检测、收集 `c_header` / `c_link`，以及**确定入口**：可达模块中唯一导出 `main` 的那个。

生成的 C 里，每个模块有一个初始化函数（放它的顶层语句），另有一个启动序列：按依赖顺序调用各模块初始化一次，最后调用入口模块的 `main()`。

`nblc` **不调用 C 编译器**：它只产出文本，`cc` / `as` / `ld` 由外层脚本或 `Makefile` 调用。

每一步之后检查 `messages.counts()[0]`，非零即停止。

## 4. 模块扫描

1. 从入口文件出发按 `import` 深度优先遍历；模块名经搜索路径解析成绝对路径。
2. 每个模块只扫**顶层**（括号深度为 0）：取 `export` 的名字、`let x = import("m")` 的模块名、`c_header`、`c_link`。
3. 用规范化绝对路径判重，同一模块只扫一次；用栈检测环。
4. `export` 里的名字必须在该模块顶层出现过，否则报错。
5. 解析阶段再逐模块 `tokenize` + `parse`，各出独立 AST。模块记录在生成代码里是静态值，`import("m")` 编译成对该记录的引用。

## 5. 调试输出格式

三种快照输出共用一个**字面量转义规则**，否则两份实现产出的基线没法逐字节比。

### 5.1 字符串与浮点的写法

**字符串**（`-tokens` 的词素、`-ast` 的 `Str` 节点、`-ir` 的 str 立即数）一律写成带引号的源码形式：

| 字节 | 写法 |
|---|---|
| `0x22` `"` | `\"` |
| `0x5C` `\` | `\\` |
| `0x0A` | `\n` |
| `0x09` | `\t` |
| `0x00` | `\0` |
| `0x20`…`0x7E` | 原样 |
| 其余 | `\xNN`，两位小写十六进制 |

**整数**一律打十进制，负数带前导 `-`；十六进制写法归一（`0x10` → `16`），`-2^63` 打印成 `-9223372036854775808`。

**浮点**一律用 `%.17g`；**若结果里没有 `.`、`e`、`E`，追加 `.0`**。

```nblang
0.0      → 0.0
1.0      → 1.0
0.0025   → 0.0025000000000000001
1e20     → 1e+20
```

`%g` 会去掉尾随零，所以 `1e20` 只有 5 个字符，不是 17 位。

补 `.0` 是为了让 AST 里能看出那是浮点字面量——`%.17g` 会把 `1.0` 打成 `1`，与整数无法区分。

**这条只管调试输出。** 语言层的 `string.to_string_float` 仍然是纯 `%.17g`（`02` §3），不补 `.0`；C 产物里的浮点字面量也是 `%.17g`。三处不要混。

### 5.2 `-tokens`

每行 `<kind> <text> @<line>:<col>`。`<kind>` 是 `04` §1 的 `TokenKind` 名字；`<text>` 是词素原文，字符串按 §5.1 转义，其余按原样。

### 5.3 `-ast`

与源码同形的紧凑形式，一条语句一行；比对前统一压掉空白。

"同形"指**结构**同形，不保证逐字：字面量按 §5.1 归一（十六进制转十进制、浮点按 `%.17g`），多余括号会被去掉，缩进不保留。

```
let x = 1 + 2;
if x < 10 { io.say(x) } else { io.say(-1) }
while i < 3 { i = i + 1 }
let f = lmb (let a) { return a + 1 };
f(1, 2)
let io = import("std/core/io");
io.say("hi")
p.x
a[0]
record[ x: 1 ]
[1, 2, 3]
{ let y = 3; y }
match v { 0 -> "零", _ -> "其他" }
for let v in xs { io.say(v) }
```

`-ir` / `-S` 到 S3 / S5 再定。

## 6. 与 `messages` 的契约

- 任何模块报错只调 `messages.error(msg, loc)`，不自己 print。
- `loc` 用 `(文件名, 行, 列)`；文件名从 `file_id` 查表得到。
- 模块不负责退出；退出决策在 `nblc.py`：`counts()[0]` 非零 → 退 1。
- 调试信息用 `messages.debug()`；拼装昂贵时先查 `messages.debugging()`。

## 7. `nblc` 自身失败的两种形式

| 情况 | 手段 | 退出码 |
|---|---|---|
| 用户源码有问题 | `messages.error()` | 1 |
| `nblc` 内部不变量被打破（AST 出现 parser 不可能产生的节点、runtime 契约与实现不一致） | `panic` | 2 |

**panic 是 assert，不是错误处理。** 每一处 panic 都应能读成"走到这里说明编译器有 bug"。凡是"用户写错了"的情形一律走 `messages.error`。

nblang 语言层的 panic（越界等）属于错误处理，那是规范的妥协——语言没有别的机制，见 `01-semantics.md` §13。

## 8. 命令行

```
nblc [-tokens|-ast|-ir|-S|-c] [-I DIR] [-deps] [--release] [-o PATH] file.mud
```

- 默认：生成 C 源码写到 `-o`；未给 `-o` 则写 stdout。
- `--release`：**不生成 panic 位置插桩**（`09` §6.1）。产物里的 panic 会退化成 `panic: <msg>`，没有 `文件:行:列`。用来构建追求速度或体积的产物，包括编译器自己。**不同模式的产物不可比，fixpoint 只在同一模式下比。**
- `-tokens`、`-ast`：按 §5 输出，供快照测试。
- `-c`：**只做前端，不生成 C**。跑完词法、语法、模块扫描与导出校验就退出，成功退 0。用来快速验证"这棵源码树能不能通过前端"。
- `-I DIR`：追加模块搜索路径，可重复。完整搜索顺序（按先后）：`-I` 给的目录、入口文件所在目录、`<入口目录>/lib`、`NBLANG_PATH` 里的目录（`:` 分隔）。先命中者胜，同名模块不构成错误——**这不是"重复定义"，是搜索路径的语义**。
- `-deps`：打印模块依赖图后退出，一行一模块，**按初始化顺序**（`09` §7）：

  ```
  <模块名>: <依赖1>, <依赖2>
  ```

  依赖按源码出现顺序、去重保首次；没有依赖写 `-`。分隔符是 `: ` 与 `, `（逗号加一个空格）。
- `-ir`：按 `09-lowering.md` §9 的格式打印降级结果，供快照测试。同一份源码的 `-ir` 输出必须稳定。
- `-S`：到 S5 再定义，此前报"尚未实现"。
- **只接受一个源文件**：它是扫描的起点，决定可达模块集合，但**不决定入口**——入口由"谁导出 `main`"决定。多文件靠 `import`，没有分离编译，也没有链接。
- **不调用任何外部程序**，因此没有 `-gcc` 一类选项。
- `-h` 退 0；`-v` 打印版本退 0；用法错误退 2。版本号随项目修订号走：stage1 当前 `0.3.48`（stage0 冻结在 `0.3.0`，两者 `-v` 不再要求逐字一致）。