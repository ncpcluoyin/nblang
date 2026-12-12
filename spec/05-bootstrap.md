# 自举能力清单（对照 `02` v3.12）

## 为什么有这份文件

自举的失败方式几乎从不是"算法写不出来"，而是**写到最后发现语言表达不了某个东西**，然后要么加特例，要么回头改设计。所以每个阶段开工前先核对这张表。

**规则：语言不为"实现方便"临时加能力。** 缺什么就在这里登记，按表格的顺序决定是补内建还是改设计。

**表里的名字都必须是 `02` 里真有的。** 出现表外名字，要么改这份表，要么改 `02`，不许在实现里悄悄多出一个函数。

## 一、编译器各阶段需要的能力

| 阶段 | 需要什么 | 由谁提供（模块.名字） |
|---|---|---|
| 读源文件 | 整个文件按字节取出 | `fs.read_file`、`array.len`、`a[i]` |
| 词法 | 取词素原文、比较字节、拼字符串 | `string.slice`、`a[i]`、`string.format`、`string.character_code`、`string.character` |
| 词法 | 判断"后面跟的是不是数字"（`-` 消歧） | `a[i]` + 字节比较 |
| 诊断 | 拼消息、转数字、判定是否着色 | `string.format`、`string.join`、`string.to_string`、`io.write(io.stderr, s)`、`io.isatty`、`io.environment` |
| 模块扫描 | 读顶层、取导出名、拼路径、去重 | `fs.read_file`、`fs.file_exists`、`fs.open`/`fs.close`；路径靠字符串拼接（模块名字符集受限，不需要路径规范化，见 `08` §1） |
| 解析 | 递归下降、列表、键值表 | `lmb` 与闭包、`array.filled`、`array.slice`、`record[…]`、`p.x` / `p.x = v`、`std/core/vec` |
| AST | 节点用 `rec`，子节点列表用 `array` | `rec`（键是 `str`） |
| 符号表 / interning | 字符串 → 下标 | `std/core/map`（编译器自己的符号表必须用它） |
| 代码生成 | 累积大段输出 | `std/core/vec` + `vec.to_array` + `string.join` |
| 输出 | 写文件或 stdout | `fs.write_file`、`io.write(io.stdout, s)` |
| 调用 C 库 | 声明即绑定，不改编译器 | `c_header` / `c_link` / `c_bind_func` / `c_bind_value`，见 `07-ffi.md` |
| 浮点 | 字面量解析、四则、格式化 | `string.parse_float` / `string.to_float` / `string.to_int` / `string.to_string` |
| 入口 | 取命令行、设退出码 | `io.arguments`、`io.exit`、`io.panic` |

结论：**上表全部落在 `02` 的原语表与 §3.1 / §3.2 里，没有遗漏。**

## 二、明确不需要、也不打算有的能力

| 能力 | 为什么不给 |
|---|---|
| 派生子进程 | `nblc` 只产文本，`cc` / `as` / `ld` 由外层脚本调用。若 `nblc` 自己调编译器，自举版永远复现不了 stage0 |
| GC | arena 永不释放；编译器是短命进程 |
| 异常 / 错误恢复 | 失败即中止，见 `01-semantics.md` §9 |
| 排序 | `rec` 与 `array` 的顺序都是确定的：`rec` 按插入序，`array` 按下标 |
| 目录遍历、通配 | 源文件位置由 `import` 的模块名给出，不需要扫描目录 |
| 字符串可变 | 用 `vec` 攒 + `join`，不用可变串 |
| 流式**输出** | 生成结果整块拼好再写一次 |

**注意一条例外**：读输入是流式的（`read_line` / `read_byte` / `read_all`）。但这是**给用户写过滤器程序用的**——编译器自己不读 stdin，它只读文件。别拿"编译器不需要"去论证这些原语该删。

## 三、每个阶段开工前的三个问题

1. 这一阶段要做的每件事，在 §一 表里都有对应的 `02` 名字吗？
2. 如果缺，是补一个原语，还是改设计让这件事不必做？（优先改设计）
3. 补进去之后，它能不能用 nblang 自己写？—— 不能的话，它才是运行时里必须存在的那层薄壳（见下）。

## 四、唯一允许"语言做不到"的地方

运行时薄壳分两类，别混：

**（a）给 nblang 用的原语** —— 就是 `02` §3 的原语表。这是 nblang 源码能看到的全部运行时能力，**多一个符号就是越界**。

**（b）编译器私有契约** —— 生成的 C 直接调用，不出现在任何 `.mud` 里。清单见 `09-lowering.md` §11：`nb_slot_*`、`nb_scope_new`、`nb_call`、`nb_match_*`、`nb_iter_*`、`nb_rec_*`、`nb_arr_*` 等。

这一类之所以存在，是因为它们要么需要 C 的控制流（作用域链、调用分派），要么需要**编译期才知道的常量**（字段键、arity、槽位号），nblang 代码里没有这些东西可写。

具体到最底层的构造：

| 薄壳 | 干什么 |
|---|---|
| `nb_read_fd` / `nb_write_fd` / `nb_open` / `nb_close` | syscall 封装 |
| `nb_isatty` / `nb_environment` | 环境 |
| arena 分配器 | `mmap` 之上的一层 bump |
| `c_bind_func` 生成的 glue | 把声明变成真实的 C 调用。**这是唯一由 C 编译器参与编译的部分**，见 `07-ffi.md` §8 |
| `nb_to_string_float` | `%.17g`。最短往返表示是另一个项目（Ryu 量级），不值得 |
| `nb_parse_float` | `strtod` |

**已经不在这里的**（全搬进 nblang 了，见 `02` §3.3）：`format` `find` `split` `parse_int` `character_code` `to_string` 的整数分支。同一条规矩：**能写成循环的，不留原语**。

除了上面这些，其余内建都应该能用 nblang 写出来。写不出来的，说明它的语义依赖了语言本身没有的东西——那是设计缺陷，不是实现问题。

**已经没有的薄壳**：`path_join` / `path_normalize`。模块名字符集受限之后，路径就是 `目录 + "/" + 名字 + ".mud"`，纯字符串拼接。这两个函数被设计掉了，不是被推迟了。

## 五、S2 之前的验收

自举第一步（Python 版 → nblang 版）通过的条件里加两条：

> 1. **nblang 版 `nblc` 的源码，只使用本文件 §一 表中出现的能力。**
> 2. **它的 `std/core` 实现，`02` §3.1 与 §3.2 的每张表都能逐行打勾。**

出现表外能力，就回头改这份表，而不是偷偷加内建。