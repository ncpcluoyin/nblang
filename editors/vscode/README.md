# nblang for VS Code

nblang（`.mud`，v4）的**语法高亮与零依赖 LSP 语言服务器**扩展。

内置纯 Node.js（零 `node_modules`、零外部依赖）JSON-RPC LSP 服务器 `server.js`：
- VS Code 扩展直接使用内置 Node 运行时启动，无需额外部署环境；
- 其他编辑器（Neovim / Helix / Zed / Emacs `eglot`）也可直接以 stdio 模式启动：
  ```sh
  node editors/vscode/server.js --stdio
  ```

## LSP 功能

- **实时诊断**：打开、保存和输入防抖时自动调用 `nblc -c`（未保存内容走临时文件，不污染工作区）；
- **自动补全**：输入 `.` 触发导入模块导出成员补全（如 `flow.`、`vec.`、`result.`），同时提供关键字、内置类型、当前文件符号与 `lmb` / `flow` / `trait` / `enum` / `record` / `import` 代码片段；
- **悬停提示（Hover）**：显示本地符号、导入模块成员（含前置 `;;` 注释）及内置关键字/类型说明；
- **定义跳转（Go to Definition）**：支持当前文件符号及跨文件跳转到 `mod.sym` 所在 `.mud` 源码；
- **文档大纲与工作区符号搜索**：识别 `let` / `var` / `enum` / `trait` / `record` / `flow` / `import`。

### 常用配置

| 设置项 | 默认值 | 说明 |
|---|---|---|
| `nblang.lsp.enabled` | `true` | 是否启用内置 LSP |
| `nblang.compilerPath` | `""` | `nblc` 路径；留空时自动查找 `stage2/bin/nblc1` 或 `stage1b/bin/nblc` |
| `nblang.includeDirs` | `[]` | 额外传给 `nblc -I` 和模块解析的目录 |
| `nblang.lsp.diagnosticsOnType` | `true` | 输入时防抖运行类型检查 |
| `nblang.lsp.debounceMs` | `350` | 输入诊断防抖间隔（毫秒） |

### 命令

- `nblang: Restart LSP Server`：重启语言服务器（也可点击右下角状态栏 `nblang`）
- `nblang: Check Current File`：立即检查当前 `.mud` 文件

## 安装

### 方式一：直接复制（最快，不需要 Node）

把整个 `editors/vscode/` 目录复制到 VS Code 的扩展目录，重启 VS Code。
目录名用 `<publisher>.<name>-<version>` 的形式（与 `package.json` 对应）：

| 平台 | 目录 |
|---|---|
| Windows | `%USERPROFILE%\.vscode\extensions\nblang.nblang-0.3.0` |
| macOS / Linux | `~/.vscode/extensions/nblang.nblang-0.3.0` |

```powershell
# Windows PowerShell，在仓库根目录执行
Copy-Item -Recurse editors\vscode "$env:USERPROFILE\.vscode\extensions\nblang.nblang-0.3.0"
```

打开任意 `.mud` 文件，右下角语言模式应显示 **nblang**。若没有自动识别，
用 `Ctrl+K M`（macOS `Cmd+K M`）手动选 nblang，或在设置里加
`"files.associations": { "*.mud": "nblang" }`。

### 方式二：打包成 .vsix

```sh
cd editors/vscode
npx @vscode/vsce package        # 需要 Node.js
code --install-extension nblang-0.3.0.vsix
```

### 方式三：用 VS Code 直接调试扩展

用 VS Code 打开 `editors/vscode/` 目录，按 `F5`（已带好 `.vscode/launch.json`），
会弹出一个装了本扩展的 Extension Development Host；在里面打开
`samples/demo.mud` 即可看效果。

## 文件

```
package.json                   扩展清单：注册 .mud、grammar 与语言配置
syntaxes/nblang.tmLanguage.json  TextMate 语法（高亮规则）
language-configuration.json     注释符 ;;、括号配对、缩进规则
samples/demo.mud                普通模块的语法示例
samples/binding.mud             绑定模块（c_header / c_bind_*）的示例
samples/v4.mud                  v4 静态新语法（类型标注/Option/vec/map/record/fn）示例
tests/check.py                  静态自检（JSON、include、正则、示例可解析）
.vscode/launch.json             F5 调试扩展
```

## 高亮范围

| 源码形态 | scope |
|---|---|
| `;; 注释` | `comment.line.double-semicolon.nblang` |
| `"字符串"`、`\n`、`\xNN` | `string.quoted.double.nblang`、`constant.character.escape.nblang` |
| `42`、`0x1F`、`1.5e-3` | `constant.numeric.integer/hex/float.nblang` |
| `let` / `var`（及被绑定的名字） | `storage.type.nblang`、`variable.other.*` |
| `lmb` / `record` / `trait` / `impl` / `flow` / `import` / `export` / `enum` | `keyword.declaration*.nblang` |
| `let Name = ...` / `enum Name` 的类型名 | `entity.name.type.nblang` |
| `|>` / `<|` / `..` 运算符 | `keyword.operator.nblang` |
| `defer` | `keyword.control.nblang` |
| 类型标注里的 `int` `float` `str` `handle` `arr` `vec` `Option` `Result` `map` `set` `fn` `Self` `null`，以及大写泛型/用户类型名（`T`、`Numeric`、`Node`） | `entity.name.type.nblang` |
| `lmb<T:Numeric>` 里的泛型参数与约束 | 尖括号为类型分隔符，`T` / `Numeric` 为 `entity.name.type.nblang` |
| `let Numeric = <int, float>;` 的类型集合尖括号 | `punctuation.definition.type.begin/end.nblang` |
| `= <int, float>` 的 `=` 与 `<` 类型集合起始 | `keyword.operator.nblang`、`punctuation.definition.type.begin.nblang` |
| 类型标注的尖括号 `<` `>` | `punctuation.definition.type.begin/end.nblang` |
| 类型标注里的 `?` `,` `(` `)` 等 | `punctuation.nblang` |
| `if` `else` `while` `for` `in` `match` `break` `continue` `return` | `keyword.control.nblang` |
| `and` `or` `not` `is` `not in` `is not` | `keyword.operator.word.nblang` |
| `null` / `_` | `constant.language.null.nblang`、`constant.other.wildcard.nblang` |
| `f(` 里的 `f` | `entity.name.function.nblang` |
| `p.x` 的 `x`、`record[ x: 1 ]` 的 `x` | `variable.other.property.nblang` |
| `+ - * / % << >> & | ^ ~ < <= == != is \|>` 等 | `keyword.operator.nblang` |
| `c_header` / `c_link` / `c_bind_func` / `c_bind_value` | `keyword.other.ffi.nblang` |
| FFI 方括号里的角色名、`handle!` | `support.type.ffi.nblang` |

`int` / `str` 等不是旧语法保留字，但 v4 静态语法会把它们作为类型名使用；
扩展在词法层把常见类型名和**大写开头的类型/泛型名**标成 `entity.name.type.nblang`
（FFI 角色仍是 `support.type.ffi.nblang`），确保在多数 VS Code 主题下 `<int>` 等尖括号类型均有着色。

## 修改与自检

规范改动时只需要改两份 JSON（主要是 `syntaxes/nblang.tmLanguage.json` 的
关键字集合）。改完跑：

```sh
python editors/vscode/tests/check.py
```

它会检查：

1. 三个 JSON 都合法；
2. `package.json` 的语言 id / `.mud` / `source.nblang` / 文件路径一致；
3. grammar 里每个 `#include` 都能在 `repository` 里找到；
4. 所有 `match` / `begin` / `end` 正则都能编译（语法里只用 Python `re`
   也支持的写法，方便用这个脚本近似验证）；
5. 注释符是 `;;`；
6. `samples/*.mud` 能被 `stage0/nblc.py -ast` 正常解析；
7. 用一个简化版 TextMate 扫描器在示例上抽查位置 → scope 的对应关系，
   确认规则顺序正确（例如 `if` 不会被函数调用规则抢走、`float` 在
   `c_bind_func(...)` 里标成类型、`x:` 才是记录字段）。

第 7 项是近似验证：真正的 Oniguruma 正则引擎比 Python `re` 严格，但这份
grammar 刻意只用两者的交集语法，所以静态检查足以覆盖绝大多数写错的情况。

## 已知限制

- LSP 依赖本地 `nblc`（`stage2/bin/nblc1` 或 `stage1b/bin/nblc`）提供实时诊断；未配置且找不到编译器时仅提供补全、悬停、跳转与大纲。
- 只支持行注释 `;;`（语言本身没有块注释）。
- 缩进规则只按 `{ [ (` / `} ] )` 判断；语言不依赖缩进。
- 语法规则与 LSP 说明对应当前 `main`（含 `trait` / `impl[...]`、内聚 `record[...]`、`flow`、`<|` / `|>`、`for` 区间与下标迭代）。