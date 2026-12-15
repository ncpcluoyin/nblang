# 模块系统（冻结 v3.33）

## 1. 模块 = 文件，模块名 = 字符串

```nblang
let io  = import("std/core/io");
let str = import("std/core/string");
let vec = import("vec");
```

- 模块名是**字符串**，不带 `.mud`。文件名 = 模块名 + `.mud`。
- 不许写 `lib/stdlib.mud` 这种物理路径——模块名由搜索路径解析，与目录布局解耦（`-I` 加目录，见 `04-interfaces.md` §8）。
- 搜索顺序：`-I` 给的目录、入口文件所在目录、`<入口目录>/lib`、环境变量 `NBLANG_PATH` 里的目录（`:` 分隔）。先命中者胜。
- **模块名字符集受限**：只能由 `[a-zA-Z0-9_]` 与作为分隔的 `/` 组成，不得以 `/` 开头或结尾、不得有连续 `//`、不得含 `.`，**且每个段的首字符必须是字母或 `_`**。因此不存在 `.` / `..` 段，**解析出的路径不需要规范化**——判重直接比字符串。少了这一步就少了一整类"同一个文件被当成两个模块"的 bug。
  段首不许是数字，是因为模块名要变成 C 标识符（`09` §3），`import("123")` 会得到 `nb_mod_123` 这种编不过的名字。
- **判重的键就是字符串**，不许做路径规范化：
  - 入口键 = 命令行参数**原样**（不转绝对路径、不改大小写）
  - 模块键 = 搜索目录原样（可能为空）+ `/` + 模块名 + `.mud`

  两个键相等即同一模块。所以不要再引入 `getcwd` / `abspath` / `normcase`——S1 里没有这些，而只要两边规则一致，边缘情况（相对 `-I` 与相对入口指向同一文件）也不会分叉。
- **入口模块名是清洗过的 basename**（`04` §1）。若它和某个 `import` 名相同：
  - 指向同一个文件 → 就是同一个模块，用先被发现的那个名字
  - 指向不同文件 → **编译错误 `duplicate module name: <名>`**。不能放过去：两个同名模块会 mangle 成同一个 `nb_mod_*`，最后是链接期重复符号，比一条干净的编译错误难查得多。

## 2. 模块的值是一个记录

**`import("m")` 求值为一个 `rec`：该模块 `export` 列出的名字 → 值。**

模块记录是**不可变快照**（v3.48）：初始化完成后字段不可再写，对模块记录（或其
别名）赋字段在运行期 panic `immutable: module record`。普通 `rec` 字段仍可写；
不可变只针对模块记录本身的 shape（`frozen=1`，见 `09` §5.12）。

因此跨模块引用就是取字段再调用，不需要任何新语法：

```nblang
let io  = import("std/core/io");
let vec = import("vec");
let xs  = vec.new();
vec.push(xs, 1);
io.say(vec.len(xs));
```

因为调用是后缀、能作用于任意表达式，`vec.push(xs, 1)` 与 `f(x)` 走同一条求值路径。

**没有东西被灌进当前作用域。** 所以：

- 不存在"导入的名字与本地名字冲突"这个问题，那条规则随之删除；
- 不存在选择性导入名单，要就 `let push = vec.push;`；
- 不存在前缀命名约定，`vec.push` 自带限定。

## 2.1 模块初始化与入口

- 每个模块的顶层语句构成它的**初始化**，在该模块首次被 `import` 时执行一次，依赖在前。
- 没有"主文件"。**入口 = 可达模块中唯一导出 `main` 的那个**，其 `main` 在全部初始化完成后被调用。
- 零个导出 `main` → 编译错误 `no entry: no module exports main`；多于一个 → 编译错误 `ambiguous entry: a, b`。
- **入口以 0 个实参调用。** 静态看不出 `main` 的元数（它是一个任意值），所以若它需要实参，是运行期 panic `arity: want <N>, got 0`，不是编译错误。

## 3. 唯一的顶层声明：`export`

```nblang
export push, len;
```

- 每模块**恰好一条**，列出对外可见的名字。必须是本模块顶层的绑定。
- 不写 `export` 的模块导出零个名字——它仍然可以被 `import`（用于触发 `c_header` 之类的副作用），但拿到的记录是空的。
- 私有函数靠约定：不写进 `export` 即可。

`c_header` / `c_link` 是编译期指令，不是绑定，不进记录，见 `07-ffi.md`。

## 4. `import` 是表达式，但位置受限

- `import("m")` 的参数**必须是字符串字面量**。
- **只允许出现在顶层 `let` 的右侧**：`let x = import("m");`。
- 出现在任何其它位置（函数体内、其它表达式的子表达式里）是编译错误。

这一条限制换来的是扫描期的便宜：编译器只需看顶层语句的形状就能确定依赖图，**不必解析任何函数体**。

## 5. 扫描期

```
模块摘要 = {
  模块名,
  解析出的绝对路径,
  export 名集合,
  依赖模块名列表,
  c_header 集合,
  c_link 集合,
}
```

1. 从入口文件出发，深度优先遍历 `let x = import("m");` 这种顶层形状。
2. 模块名经搜索路径解析成绝对路径；用**解析出的路径字符串**判重（模块名不含 `.`/`..`，无需规范化），同一模块只扫一次。
3. 用栈检测环，成环即编译错误。
4. `export` 里的名字必须在该模块顶层出现过，否则报错。
5. 解析阶段再逐模块 `tokenize` + `parse`，各出独立 AST。跨模块引用一律以扫描期得到的导出表为准，未导出即**编译期错误**。

## 6. 编译期就确定的东西

| 东西 | 什么时候确定 |
|---|---|
| 导出名是否存在 | 扫描期 |
| 跨模块字段是否合法 | 解析期，依据导出表 |
| 循环依赖 | 扫描期 |
| 需要哪些 `c_header` / `c_link` | 扫描期（对所有可达模块取并集） |
| 哪些模块不参与生成 | 扫描期（没被 import 的不编译） |

`nblc -deps` 打印模块依赖图。

## 7. `std` 分两层

| 层 | 实现方式 | 依赖 |
|---|---|---|
| `std/core` | **薄绑定模块 + 纯 nblang 模块**，见下 | 只依赖语言本身与 runtime 薄壳，**自举链上可用** |
| `std/c` | `c_bind_func` 绑到 C 库 | 依赖 libc / 第三方 |

`std/core` 里有两类模块，别混：

- **薄绑定**（一层 `c_bind_func`，没有逻辑）：`io` `array` `string` `type`。它们把 `02` 原语表里的符号搬成 nblang 名字——因为语言没有全局函数名（`02` §3.0）。
- **纯 nblang**（只用别的 `std/core` 模块）：`fs` `vec` `map`。它们能写出来，正说明这些功能不该进 runtime。

S7 的目标是全链脱离 libc，只有 `std/core` 能在那里活下来。注意：到 S7 时 `io`/`array`/`string`/`type` 绑的不再是 libc，而是你自己写的 runtime（符号名不变）。往 `std/c` 里塞功能就是给 S7 加债。

## 8. 绑定层不与头文件一一对应

`std/c` 里的名字是**给人用的**，不是 C 头文件的镜像：

```nblang
;; std/c/z.mud
c_header "zlib.h";
c_link "z";

let crc32    = c_bind_func("crc32", [int, str], int);
let compress = c_bind_func("compress2", [out_bytes, str, int], bytes);

export crc32, compress;
```

`std/core/io` 则是薄绑定，导出 runtime 原语（`02` §3.1）：

```nblang
;; std/core/io.mud
let string   = import("std/core/string");

let read_fd  = c_bind_func("nb_read_fd",  [int, int], str);
let write_fd = c_bind_func("nb_write_fd", [int, str], none);
let isatty   = c_bind_func("nb_isatty",   [int], int);

let stdin = 0;  let stdout = 1;  let stderr = 2;

let write = lmb (let fd, let s) { write_fd(fd, s) };
let say   = lmb (let x) { write(stdout, string.format("{}\n", [x])) };

export read_fd, write_fd, isatty, stdin, stdout, stderr, write, say;
```

于是语言里只有 `io.say`，`fwrite` 与 `puts` 的区别不出现在用户代码里。

## 9. 明确不做

| 不做 | 理由 |
|---|---|
| 循环依赖 | 技术上多数可解，但绝大多数是设计错误；禁掉最省事 |
| 条件导入 | `import` 只许出现在顶层 `let`，位置固定 |
| 重命名导入（`as`） | 不需要：`let 短名 = mod.长名;` 就是重命名 |
| 动态导入 / 运行期加载 | 与"编译期确定一切"相反 |
| 名字空间嵌套（`a::b`） | `vec.push` 已经够用 |
| 导出函数之外的实体 | 记录里可以放任何值，这是特性不是限制 |