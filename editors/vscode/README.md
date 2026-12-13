# nblang for VS Code

nblang（`.mud`，规范 v3.21）的**语法高亮**扩展：关键字、运算符、数字、字符串、
记录字段、函数调用，以及 FFI 角色（`int` / `float` / `str` / `value` /
`handle` / `out_bytes` / `rest` / `handle!` …）。

只做词法高亮，不含语言服务器：没有补全、跳转、诊断、格式化——那些需要另外
实现 LSP（`nblc` 目前只产 C 源码，见 `spec/04-interfaces.md`）。

## 安装

### 方式一：直接复制（最快，不需要 Node）

把整个 `editors/vscode/` 目录复制到 VS Code 的扩展目录，重启 VS Code。
目录名用 `<publisher>.<name>-<version>` 的形式（与 `package.json` 对应）：

| 平台 | 目录 |
|---|---|
| Windows | `%USERPROFILE%\.vscode\extensions\nblang.nblang-0.1.0` |
| macOS / Linux | `~/.vscode/extensions/nblang.nblang-0.1.0` |

```powershell
# Windows PowerShell，在仓库根目录执行
Copy-Item -Recurse editors\vscode "$env:USERPROFILE\.vscode\extensions\nblang.nblang-0.1.0"
```

打开任意 `.mud` 文件，右下角语言模式应显示 **nblang**。若没有自动识别，
用 `Ctrl+K M`（macOS `Cmd+K M`）手动选 nblang，或在设置里加
`"files.associations": { "*.mud": "nblang" }`。

### 方式二：打包成 .vsix

```sh
cd editors/vscode
npx @vscode/vsce package        # 需要 Node.js
code --install-extension nblang-0.1.0.vsix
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
| `lmb` / `record` / `import` / `export` | `keyword.declaration*.nblang` |
| `if` `else` `while` `for` `in` `match` `break` `continue` `return` | `keyword.control.nblang` |
| `and` `or` `not` `is` `not in` `is not` | `keyword.operator.word.nblang` |
| `null` / `_` | `constant.language.null.nblang`、`constant.other.wildcard.nblang` |
| `f(` 里的 `f` | `entity.name.function.nblang` |
| `p.x` 的 `x`、`record[ x: 1 ]` 的 `x` | `variable.other.property.nblang` |
| `+ - * / % << >> & | ^ ~ < <= == != is` 等 | `keyword.operator.nblang` |
| `c_header` / `c_link` / `c_bind_func` / `c_bind_value` | `keyword.other.ffi.nblang` |
| FFI 方括号里的角色名、`handle!` | `support.type.ffi.nblang` |

`int` / `str` 等**不是语言保留字**（可以拿来当变量名），所以只在
`c_bind_func(...)` / `c_bind_value(...)` 的括号内标成角色类型，别处不标。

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

- 只有高亮：没有补全、定义跳转、错误下划线、格式化、重命名。
- 不做语义分析：`std.say` 和普通变量一样按位置高亮，不区分是不是模块导出。
- 只支持行注释 `;;`（语言本身没有块注释）。
- 缩进规则只按 `{ [ (` / `} ] )` 判断；语言其实不依赖缩进，缩进纯属给人看。
- 关键字集合对应规范 v3.21（`spec/changelog.md`）；规范若再改，记得同步 grammar。