# nblang

nblang 是一门小而统一、可自举的静态类型语言：编译到确定性的 C99 代码，再由 C 编译器链接轻量运行时 `runtime/nbrt_*.c` 生成原生可执行文件。

```text
.mud 源码  --nblc (stage2, 自举 nblang)-->  确定性 C99  --cc-->  原生可执行文件
                                              + runtime/nbrt_*.c（C 运行时）
```

核心设计哲学是 **统一（Unity）与极简关键字**：
- 绑定只有 `let`（只读）与 `var`（可写）两种；类型别名、泛型别名、类型集、`trait` 与 `impl` 全部统一归并到 `let`（已移除 `type` / `new`，无 `as` 关键字）。
- 函数只有 `lmb` 一种写法；块、`if`、`while`、`for`、`match`、`record`、数组和调用都是表达式。
- `{}` 恒为块、`[]` 恒为数据/声明体、`()` 恒为调用与分组、`<>` 恒为类型参数与标注。
- 缩进无意义，注释是 `;;`，语句以 `;` 结束。

---

## 当前状态

- **主编译器**：[`stage2/`](stage2/)（完全用 nblang 编写的自举编译器，二进制 `stage2/bin/nblc1(.exe)`），可通过 `python3 bootstrap.py` 验证 fixpoint。
- **一键驱动**：[`tools/nbl.py`](tools/nbl.py)（支持 `nbl run` / `nbl build` / `nbl check`，自动链接 `runtime/nbrt_*.c` 并透传 `main` 退出码）。
- **C 种子**：[`stage1b/seed/nblc.c`](stage1b/seed/nblc.c)。
- **编辑器支持**：零依赖纯 Node.js LSP + VS Code 扩展 [`editors/nblang-0.3.0.vsix`](editors/nblang-0.3.0.vsix)（详见 [`editors/vscode/README.md`](editors/vscode/README.md)）。
- **语法规范、标准库与进度**：[`docs/syntax-freeze.md`](docs/syntax-freeze.md)、[`docs/stdlib.md`](docs/stdlib.md)、[`docs/progress.md`](docs/progress.md)、[`docs/bootstrap.md`](docs/bootstrap.md)。

> `stage0/`（Python）与 `stage1/`/`stage1a/` 仅作为历史冻结锚点保留，不再接受新功能。

---

## 语法速览

### 1. 统一 `let`、短 lambda 与基础控制流

```nblang
import [ io: "std/core/io", "std/core/string" ];

let Numeric = <int, float>;
let add = lmb (x<int>, y<int>)<int> { x + y };   ;; 参数可省略 let；可变参数写 var
let id = lmb (x) { x };                          ;; 短闭包，支持调用点推断与单态化

let main = lmb ()<int> {
  var total = 0;
  for i in 0..10:2 { total = total + i };        ;; 左闭右开区间 [0, 10)，步长 2
  for i, ch in "abc" {                           ;; 带下标迭代（兼容数组/vec/str/map/区间）
    io.write(io.stdout, string.format("{}:{}\n", [i, ch]));
  };
  0                                              ;; main 返回 int 直接透传为系统退出码
};
export main;
```

- `for` 循环同样支持省略 `let`；负步长如 `0..10:-3` 从 `end - 1` 倒序走到 `>= start`（保持左闭右开语义），步长为 `0` 不执行。
- `import` 支持 `import "std/core/io";`、`import wf: "std/core/flow";`、`import [ "std/core/vec", res: "std/core/result" ];`。

### 2. Trait、`impl[...]`、泛型特化与内聚 `record[...]`

```nblang
let Show = trait[ show: fn(Self)<str> ];
let Sink<Item> = trait[ push: fn(Self, Item)<Self> ];

;; 开放式外部实现 + 3 档特化优先级（具体类型 > 复合泛型 > 裸泛型，歧义报错）
let Show<T> = impl[ show: lmb (x<T>)<str> { "any" } ];
let Show<Option<T: Show>> = impl[ show: lmb (o<Option<T>>)<str> { ... } ];
let Show<int> = impl[ show: lmb (x<int>)<str> { string.format("{}", [x]) } ];

;; 内聚 record[...] 聚合糖：字段、固有方法/构造器、Trait 实现写在一起
let Point = record[
  x: int,
  y: int,
  new: lmb (x<int>, y<int>)<Point> { record[ x: x, y: y ] },
  dist2: lmb (self)<int> { self.x * self.x + self.y * self.y },
  Show: impl[
    show: lmb (self)<str> { string.format("({},{})", [self.x, self.y]) },
  ],
  Sink<int>: impl[
    push: lmb (self, v<int>)<Point> { self.x = self.x + v; self },
  ],
];
```

- Trait 实现**必须**使用 `impl[...]`（旧 `let Show<Point> = record[...];` 写法已移除并直接报错）。
- 在 `impl[...]` 与固有方法中，首个 `self` 参数可省略类型标注（自动按外层 `Self` 补齐推断）。
- 全部采用编译期静态单态化派发，零虚表、零额外运行时开销。

### 3. 数据流主线：`Source -> |> / flow -> <| Sink`

运算符分工明确：
- **`|>`（右接函数 / 方法）**：数据变换，`raw |> parse |> format |> io.stdout.write`
- **`<|`（左接 `Sink` 目标）**：数据写入，`io.stdout <| (raw |> parse |> format)`

```nblang
import [
  io: "std/core/io",
  src: "std/core/source",
  "std/core/string",
];

;; io.stdout / io.stderr / io.stdin 是 Stream (record[fd:int])
;; 同时实现 Sink<str> 与 Source<str>（单向流允许另一方向的方法保持悬空 / do-nothing）
io.stdout <| "hello" <| " " <| "nblang\n";
"from pipe\n" |> io.stdout.write;

;; Source<Item> 直接接入 for 循环（支持带下标 for i, x）
for line in io.stdin {
  line |> io.stdout.write;
};

;; Source -> |> / flow -> <| Sink
let xs = src.range(0, 5) |> src.collect_int;
let v = 3 |> flow<int>[ inc, dbl ];              ;; 纯静态 flow 零分配内联展开为 dbl(inc(3))
io.stdout <| (v |> string.to_string) <| "\n";
```

- `flow<Ctx>[...]`（纯链）与 `flow<Ctx, E>[...]`（`Result` 链，自动提升纯步骤）无需手动 `import`。
- 任何包含 `__call: fn(...)<R>` 的 `record` 可直接调用、接入 `|>` 或隐式转为 `fn`。
- `if` / `match` 分支合并自动统一枚举变体类型变量，支持上下文推断 `result.ok` / `result.err` / `option.none`。

### 4. 标准库与 FFI

- `stage2/std/core/`：`array`、`vec`（含 `filter`/`fold`/`find`/`zip`/`take`/`skip`）、`map`、`set`、`string`、`option`、`result`、`flow`、`sink`、`source`、`sort`、`io`（`Stream`/`stdin`/`stdout`/`stderr` 纯 `record + trait + impl`）、`fs`、`gc`、`path`、`cli`、`json`。
- FFI：`c_header` / `c_link` / `c_bind_func` / `c_bind_value` / `c_bind_field` / `c_bind_field_set` / `c_bind_deref` / `c_bind_deref_set` / `c_bind_alloc`。

---

## 目录结构

```text
stage2/          当前主编译器源码（nblang 自举）与自带标准库 stage2/std/core/
stage1b/         C 种子 stage1b/seed/nblc.c（用于重建自举链）
runtime/         C99 运行时（nbrt.h + nbrt_*.c）
tests/           回归测试（tests/v4/run.py 等）
bootstrap.py     统一自举脚本（重建 seed、编译 stage2、校验 fixpoint、更新 seed）
tools/           静态检查脚本（tools/check_static.py）
editors/vscode/  VS Code 扩展与零依赖 Node.js LSP 服务器（含 nblang-0.3.0.vsix）
docs/            语法冻结基线、自举流程与进度快照
stage0/          冻结的 Python 历史实现（参考锚点）
```

---

## 快速开始

### 依赖

- **C 编译器**：C99（默认 `gcc`，如 MSYS2 UCRT64 `gcc`）
- **Python**：3.9+（用于自举/测试脚本）
- **Node.js**（可选）：运行 VS Code 内置 LSP 或 stdio LSP 服务器

### 自举与重建（统一使用 `bootstrap.py`）

```powershell
# 默认自举并校验 fixpoint（stage1b/bin/nblc 缺失时自动从 seed 构建）
python3 bootstrap.py

# 强制从 stage1b/seed/nblc.c 重建 stage1b 并校验 fixpoint
python3 bootstrap.py --rebuild-seed

# 使用指定编译器自举
python3 bootstrap.py --from build/nblc1_prev.exe

# fixpoint 通过后同步更新 stage1b/seed/nblc.c 并重建 stage1b/bin/nblc
python3 bootstrap.py --update-seed
```

### 编译并运行一个 `.mud` 程序（推荐使用 `tools/nbl.py`）

```powershell
# 一键类型检查
python3 tools/nbl.py check app.mud

# 一键编译并运行（自动链接 runtime/nbrt_*.c，透传 main 退出码）
python3 tools/nbl.py run app.mud -- --flag --name=nblang

# 一键编译为可执行文件
python3 tools/nbl.py build app.mud -o build\app.exe --release
```

高级用法（手动调用 `nblc1` 与 `gcc`）：

```powershell
stage2\bin\nblc1.exe -I stage2 -o build\app.c app.mud
gcc -O2 -w -Iruntime build\app.c `
  runtime/nbrt_core.c runtime/nbrt_data.c runtime/nbrt_ffi.c `
  runtime/nbrt_gc.c runtime/nbrt_io.c runtime/nbrt_value.c `
  -lm -o build\app.exe
.\build\app.exe
```
```

### 常用检查与测试

```powershell
python3 tests/v4/run.py stage2/bin/nblc1.exe   # 全量 v4 回归（357 项）
python3 tools/check_static.py                  # stage2 静态类型注解检查
python3 editors/vscode/tests/check.py          # VS Code 扩展与语法自检
```

---

## 命令行选项（`nblc1`）

```text
nblc [-tokens|-ast|-ir|-c] [-I DIR] [-deps] [-o PATH] [-v] [-V] file.mud
```

| 选项 | 行为 |
|---|---|
| （默认） | 生成确定性 C99 源码（`-o` 写文件，否则写 stdout） |
| `-c` | 仅运行前端与类型检查，不生成 C |
| `-tokens` / `-ast` / `-ir` / `-deps` | 输出 token 流、AST、降级 IR 或模块依赖图 |
| `-I DIR` | 追加模块搜索路径（可重复） |
| `-o PATH` | 输出 C 文件路径 |
| `--release` | 关闭 panic 位置插桩，体积更小、速度更快 |
| `-v` / `-V` | 打印版本号 / 详细阶段日志 |
