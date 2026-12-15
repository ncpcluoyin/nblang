# std 与 runtime 契约（冻结 v3.35）

## 0. 原则：编译器里没有"名字 → 语义"的表

v1.0 之前，编译器持有一张内建动词表。那是最割裂的地方：关键字在语法里，内建在表里，用户函数在源码里，三者互不相干。

现在编译器只知道三件事：

| 类别 | 例子 |
|---|---|
| **语法关键字** | `let` `var` `if` `while` `for` `match` `lmb` `import` `export` `c_header` `c_link` `c_bind_func` `c_bind_value` |
| **运算符与优先级** | `+ < == and or not in is` …，纯语法，见 `00-syntax.md` §2 |
| **名字是绑定** | 其余一切，绑的值可能是 `function`、常量、任何东西 |

名字一律是普通绑定，与用户变量同类。实现来源有三种，**声明形式只有一种**（`c_bind_func` 或 `lmb`）：

```nblang
let len    = c_bind_func("nb_len",  [value], int);          ;; runtime 原语
let crc32  = c_bind_func("crc32",  [int, str], int);        ;; 外部 C 库
let say    = lmb (let x) { write(1, string.format("{}\n", [x])) };  ;; 纯 nblang 实现
```

（上面 `say` 里的 `write` 和 `string` 来自同一模块的其它绑定与 import；`std/core/io` 的完整形态见 `08-modules.md` §8。）

编译器只需要认识 `c_bind_func` 这一种外部声明，并把它翻译成对符号的调用。它不知道 `len` 做什么，也不需要知道。

**运算符不在此列。** `+` 是语法：解析器按优先级构造树，代码生成期调用 runtime 的辅助符号（`nb_add` 等）。这些辅助符号的签名是**编译器与 runtime 之间的私有契约**，不通过 `c_bind_func` 声明，也不出现在任何 `.mud` 里。为什么必须这样：没有语法层面的运算符就没有优先级，而优先级是这套文法能读的前提。

**代价与自由**：`+` 可以内联成一条指令，也可以调 `nb_add`。规范只要求语义一致，不承诺性能。

## 1. 参数角色与返回角色

**角色表的唯一出处是 `07-ffi.md` §2 与 §3**，本文件不再重复一份——重复过一次，结果是两边都过期。

摘要（不完整，以 `07` 为准）：

- 参数：`int` `float` `str` `cstr` `value` `handle` `out_bytes` `out_buf` `int_ptr` `float_ptr` `rest`
- 返回：`int` `float` `str` `handle` `handle!` `status` `bytes` `none` `value`

两条用得最多的说明：

- **`value` 是让 runtime 自己分派的通道**：`len` 要同时接受 str、arr 与 rec，靠它。只有绑定 nbrt 自己的函数时才用它，绑 C 库一律用标量角色。
- **`rest` 是变长通道**：`format`、`split`、`record` 靠它。它只用于 runtime 原语，外部 C 库的变参函数不支持（`07` §9）。

## 2. 三层，不是一层

| 层 | 模块 | 实现 | 依赖 |
|---|---|---|---|
| runtime | `nbrt`（C） | 算术、内存、字节、syscall | 无 |
| `std/core` | `.mud` | runtime 原语的声明 + nblang 写的组合层 | 只依赖 `nbrt` |
| `std/c` | `.mud` | 外部 C 库绑定 | libc / 第三方 |

`06-roadmap.md` 的 S7 要求全链脱离 libc，只有前两层能在那里活下来。

## 3. runtime 契约

`nbrt` 导出的符号。**这里是语义的定义处**，编译器不参与。

**物理组织不限。** `nbrt` 可以是一个 `nbrt.o`、多个 `.o`、或一个静态库；热路径函数还可以是 `runtime/nbrt.h` 里的 `static inline` 定义（`09` §8）。编译器只按符号名引用，不关心它落在哪个目标文件里——所以拆开只影响链接，不影响产物文本，也不影响 fixpoint。

原语按主题分组进 `std/core` 的小模块，模块内用短名导出：

| 模块 | 导出 | 实现 |
|---|---|---|
| `std/core/array` | `filled` `len` `at` `set_at` `slice` `grow`（**定长**，没有任何增长操作；`grow` 返回新数组，不改原数组）；`len` 同时接受 str 与 rec | 薄绑定 |
| `std/core/string` | `format` `join` `find` `split` `character_code` `character` `from_bytes` `parse_int` `parse_float` `to_string` | 混合，见 §3.3 |
| `std/core/io` | `read_fd` `write_fd` `open` `close` `isatty` `environment` `arguments` `exit` `panic`，加上 §3.1 规定的便利层 | 薄绑定 + nblang |
| `std/core/fs` | `file_exists`（再导出原语），加上 §3.1 规定的便利层 | 薄绑定 + nblang |
| `std/core/type` | `type_of` `to_float` `to_int` | 薄绑定 |
| `std/core/record` | `field` `set_field` `has_field` `keys` | 薄绑定 |

"薄绑定" = 一层 `c_bind_func`，没有逻辑；"nblang" = 用语言自己写。后者的多少决定了 runtime 多大，**能写的一律写成 nblang**。

### 3.0 原语不是全局名字

下表每个原语都由**且仅由**一个 `std/core/*` 模块导出：

```nblang
let io = import("std/core/io");
io.read_fd(io.stdin, 4096)          ;; ✓
read_fd(0, 4096)                    ;; ✗ 语言没有全局函数名
```

语言里没有内置函数，也没有全局绑定的运行时符号——只有关键字和字面量是"自带"的。分组表（§3 顶部那张）就是"谁导出谁"的唯一答案，所以同一个功能不会有两种调用方式。

**"唯一"约束的是导出。** 运行时原语可以被多个 `std` 模块在内部**私有**再绑一次，只要只有一处 `export` 它。这不是例外而是必需：`std/core/string` 要用 `panic`，`std/core/io` 要 import `string` 来 `format`，只允许一处导出的绑定就会成环。

私有再绑定还有第二个用途（v3.42）：**少一层调用**。`std/core/string` 的
逐字节循环（`find` / `parse_int` / `format`）与 `std/core/vec` 的 `push` /
`get` / `set` 原来每读写一个元素都绕道 `array.at` —— 一次自举要走上千万次。
它们在模块内私有绑定了 `nb_at` / `nb_len` / `nb_set_at` / `nb_filled` /
`nb_arr_grow`，内部循环直接打原语，导出的名字与行为完全不变（`at` / `len`
仍是唯一的对外入口，仍只有 `std/core/array` 导出）。配合 `09` §5.11 的
"直接调用"，这里的一次元素访问从两趟闭包调用降到一次 C 调用。

### 3.1 `std/core` 必须提供的接口

**这一节是规范，不是建议。** 原语精简是为了让 runtime 小，但用户不该为此写样板代码——所以便利层同样要有名字，缺了就是实现不合规。

读的粒度，四种都要有：

| 名字 | 输入 | 输出 | 语义 |
|---|---|---|---|
| `read_fd` | `fd, max` | str | **原语**。一次 `read(2)`，可能比 `max` 短，`""` 是 EOF |
| `read_byte` | `fd` | int 或 `null` | 一个字节；EOF 给 `null` |
| `read_line` | `fd` | str 或 `null` | 一行，**不含行尾换行**；EOF 且无残留给 `null`；最后一行没有换行也算一行，下次 null |
| `read_all` | `fd` | str | 读到 EOF 的全部字节 |

文件层：

| 名字 | 所在模块 | 语义 |
|---|---|---|
| `read_file` | `std/core/fs` | 整个文件，等价于 `open` + `read_all` + `close` |
| `write_file` | `std/core/fs` | 覆盖写整个文件 |
| `file_exists` | `std/core/fs` | 0/1，可读且存在 |

输出便利层（`std/core/io`）：

| 名字 | 语义 |
|---|---|
| `write(fd, s)` | 写字符串，不追加换行 |
| `say(x)` | `write(stdout, to_string(x))` 再补 `"\n"` |
| `print(x)` | 同上，不补换行 |

### 3.2 容器库必须提供的名字

`vec` 与 `map` 是库不是原语（C 没有），但**接口同样归规范管**：

| 模块 | 必须导出 |
|---|---|
| `std/core/vec` | `new` `push` `pop` `get` `set` `len` `reserve` `to_array` |
| `std/core/map` | `new` `put` `get` `has` `remove` `keys` `len` |

### 3.2.2 `map` 的行为

**查找必须均摊 O(1)。** 这是唯一一条关于实现复杂度的硬规定，理由见 §4：编译器拿它建符号表，它的复杂度就是编译器性能的下限。线性查找（逐条比键）**不合格**——条目上到几千就变成平方级。

实现方式不限：哈希桶 + 一条插入序的键数组，或任何能同时满足下表的做法。**语义**是规定：

| 操作 | 语义 |
|---|---|
| 键类型 | 只收 `str`。传别的类型，`==` 会在 `01` §6 处按"引用类型用了 `==`"或"类型混搭"决定，库不做额外检查 |
| `new()` | 空 map |
| `put(m, k, v)` | 键不存在 → 追加到插入序尾部；键已存在 → **只换值，位置不变** |
| `get(m, k)` | 不存在给 `null`。与"存在但值是 `null`"**不区分**，要区分先用 `has` |
| `has(m, k)` | 0/1 |
| `remove(m, k)` | 存在则删除，**其余键的相对顺序不变**；不存在则什么都不做 |
| `keys(m)` | 按当前插入序返回 **新数组**，长度 = `len(m)`，不暴露内部容量 |
| `len(m)` | 元素个数 |

插入序是全语言唯一稳定的遍历顺序，`09` §10 第 6 条靠它。**插入序与哈希无关**：哈希只决定查找走哪条路，不决定 `keys` 的顺序。

`vec` / `map` 是库不是原语，但接口、上面这张表、以及 O(1) 这一条都归规范管。

### 3.2.1 `vec` 的内部形状

**这个记录的字段集是规范的一部分**，因为 `keys` 与直接字段访问是可观察的——两份实现的 vec 形状不同，`keys(v)` 的输出就不同。

```nblang
record[ blocks: [], size: 0 ]       ;; blocks 是指针数组，size 是逻辑元素数
```

- 块大小**固定 32**（2 的幂，除法即移位）。元素 `i` 在 `blocks[i / 32][i % 32]`。
- `blocks` 的长度是**高水位**，`pop` 不缩回。

四个行为要点，缺一条实现就不合规：

| 项 | 规定 |
|---|---|
| 越界 | `get` / `set` 必须自己查 `i < 0 or i >= size`，panic `vec: index out of range`。不能指望 `array.at`——它只检查块自己的 32 格，块内越界处是 `null`，会静默返回值 |
| `pop` 空 | panic `vec: pop from empty` |
| `push` 扩容 | 只有当 `size / 32 + 1` 超过 `blocks` 长度时才追加一块；追加用 `array.filled(32, null)`，`blocks` 本身用 `array.grow` 增长 |
| `reserve(v, n)` | 保证后续 `n` 次 `push` 不分配。`n` 小于当前容量时什么都不做 |

`to_array` 返回一个截到 `size` 的新数组（`string.join(vec.to_array(v), "")` 靠它）。

**为什么分块而不是一个连续数组**：连续数组每次扩容都要复制全部元素，旧缓冲区留在 arena 里永不回收——容量 1,2,4,… 翻倍的总量约为终值的 4 倍。分块之后复制的是块指针（每 32 个元素一个），同样的增长只留下约 12% 的垃圾；配合 `array.grow` 的原地延长，顺序 `push` 时接近零。

### 3.3 `std/core/string` 里哪些必须用 nblang 写

**能写成循环的，一律不留原语。** 这不只是省 C 代码：编译器自己天天用这几个函数，它们在 nblang 里跑得通，才算证明了语言够用。

| 导出名 | 用什么写 | 需要的原语 |
|---|---|---|
| `find(s, sub, from)` | 逐字节比较 | `array.len`、`at` |
| `slice` | 转发 | `nb_slice` |
| `character_code(s)` | `at(s, 0)` | `at` |
| `character(n)` | 转发 | `nb_character` |
| `from_bytes(a, i, j)` | 转发 | `nb_from_bytes` |
| `split(s, sep)` | `find` + `slice` 循环 | 上面三个 |
| `parse_int(s)` | 逐字节累积，处理符号与空白，溢出检查 | `array.len`、`at` |
| `to_string(x)` | `type_of` 分派；int 写进**模块级 scratch 数组**再 `from_bytes`；float 调 `to_string_float`；str/null 直通 | `type_of`、`from_bytes`、`nb_to_string_float` |
| `format(tpl, args)` | `args` 是数组。扫 `{}` / `{{` / `}}`，先算总长、写进目标 scratch 数组，最后一次 `from_bytes` | `find`、`slice`、`to_string`、`from_bytes` |

**`len` 只有 `std/core/array` 一个来源**（它同时接受 str、arr、rec）。`std/core/string` 内部用 `array.len`，但**不再导出一份**——同一种功能在两个模块里各有一个名字，就是"两种写法"。

`join` 保持原语是**唯一的技术性例外**：它是字符串的唯一构建手段，必须一次分配、一次 `memcpy`。用 nblang 写它就得先有字符串拼接，那就成了"用拼接实现拼接"。

上面每个函数的**边界行为**（`{}` 数与实参不符要 panic、`{{` 转义、`parse_int` 溢出、`to_string` 的 int 负号）在 `01` 与本节都已写死，实现照抄即可，不需要自己发明。

### 3.3.1 构造字符串的成本模型

这一节是**规范**，不是建议。实测过：`format` 若按"每位数一个 `character`、每段一次 `join`"的老写法，每次调用做 10~20 次分配，10 万次就是 4.5 秒——比 CPython 慢一个数量级。

两条要求：

1. **字符串函数的分配次数是 O(1)，与输出长度无关。** 允许的分配只有两种：结果本身，以及必要时的目标缓冲区——用**模块级 `arr` 复用**，`array.set_at` 写入，最后 `from_bytes` 一次成串。
2. **`join` 的实现必须是 O(总字节数)**：一次分配 + 逐段 `memcpy`，不许退化成"反复追加、每次重分配"。

于是 `to_string(int)` 是"写 scratch → `from_bytes`"（1 次分配），`format` 是"算总长 → 写目标数组 → `from_bytes`"（2 次分配），都与参数个数无关。

**每个用 scratch 的函数各用一个模块级缓冲，不许共用。** `format` 转换实参时会调用 `to_string`，两者共用一个数组就会互相覆盖——这是这套写法唯一的坑。

`from_bytes` 的存在就是为了这条：它是 `at(str, i)` 的逆运算，让"先写到可写数组、再一次成串"成为可能。没有它，nblang 侧只能靠 `character` + `join`，每次转换都要分配一串中间对象。

句柄名字：

```nblang
let stdin  = 0;
let stdout = 1;
let stderr = 2;
```

于是日常写法是：

```nblang
let io  = import("std/core/io");
let fs  = import("std/core/fs");

let src  = fs.read_file("a.mud");        ;; 整个文件
let line = io.read_line(io.stdin);       ;; 一行，null 表示没了
let rest = io.read_all(io.stdin);        ;; 剩下全要
let one  = io.read_byte(io.stdin);       ;; 一个字节的码位
```

**`read_line` 的行为**（不带换行、EOF 无残留给 `null`、末行无换行仍算一行）就是上面那张表，那是规范。**怎么实现是自由的**：可以拿模块级 `var` 攒缓冲，也可以每次读一个字节直到换行（stage0 走的是后者，完全无状态）。语言不为它加隐式状态，实现也不必。

内建类型 `arr` / `str` **只由字面量构造**（`[]`、`[1,2,3]`、`"…"`、`record[…]`），没有 `array.new()` 这类函数式构造——否则同一个东西就有两种写法。想给构造起名字的是**你自己的模块**，例如 `vec.new()`。

### 判定标准：C 有没有

| C 有对应物 | 处理 |
|---|---|
| 有（`long` `double` `char*` `struct` 数组 函数指针 `void*`） | 内建值类型 + 字面量 + runtime 原语 |
| 没有（可增长数组、哈希表、JSON、正则……） | **写成库**，不许进 runtime |

按这条，下面两样必须是库，不能是原语：

| 库 | 为什么不是原语 |
|---|---|
| `std/core/vec` | 可增长数组是 `std::vector`，C 没有 |
| `std/core/map` | 哈希表是 `std::unordered_map`，C 没有 |

两者都用"`record[…]` 包一层 + 定长数组 + 手写增长/散列"实现，**全部是 nblang 代码**。这也顺带把语言自身的表达能力压了一遍：写不出来，说明缺能力，而不是缺原语。

**编译器自己的符号表就用 `std/core/map`。** 这是一条自我检验：如果编译器能用这个库建符号表，它就不是摆设。

但它同时是一条**性能下界**：编译器的每张表都建在它上面。所以 `§3.2.2` 要求查找均摊 O(1)，这不是可选优化——线性查找会让编译器在几万 token 的规模上变成平方级（实测过：`lower` 阶段慢 11 倍，比 CPython 还慢）。

### 算术与位运算

这一节的符号**不是绑定**，是编译器私有契约（`09` §11）：运算符是语法，生成代码直接调它们，所以签名一律是裸 `NbVal`。

| 名 | 符号 | 签名 | 语义 | panic |
|---|---|---|---|---|
| `+` `-` `*` | `nb_add` `nb_sub` `nb_mul` | `NbVal, NbVal → NbVal` | 同为 int 则整数回绕；任一 float 则提升 | 非 int/float |
| `/` `%` | `nb_div` `nb_mod` | 同上 | int 则截断除法；`%` 仅 int | 除零、`%` 遇 float |
| `negate` | `nb_negate` | `NbVal → NbVal` | 保持类型 | 非 int/float |
| `&` `\|` `^` | `nb_and` `nb_or` `nb_xor` | `NbVal, NbVal → NbVal` | 仅 int | 非 int |
| `~` | `nb_not_bits` | `NbVal → NbVal` | 仅 int | 非 int |
| `<<` `>>` | `nb_shl` `nb_shr` | `NbVal, NbVal → NbVal` | 仅 int，移位量 `&63` | 非 int |
| `not` | `nb_not` | `NbVal → NbVal` | 逻辑非，0→1 | 非 int |

### 比较

| 名 | 符号 | 语义 | panic |
|---|---|---|---|
| `<` `<=` `>` `>=` | `nb_lt` `nb_le` `nb_gt` `nb_ge` | 同 int、同 float、同 str，或 int 与 float **混搭**（按 `01` §6 提升为 double） | 其余组合 panic `cannot compare <type> and <type>`；`arr` / `rec` / `function` / `handle` 一律不可比 |
| `=` `!=` | `nb_eq` `nb_ne` | 值相等：同为数值时提升比较、同为 str 时按字节、null 只等 null；**非数值混搭（如 int 对 str）返回 0，不 panic** | 只有 `arr`/`rec`/`function`/`handle` 参与时 panic `use is` |
| `is` `is not` | `nb_is` | 同一性：只接受 arr / rec / function / handle / null | 值类型用了就 panic `is needs reference values` |

### 数据

**定长**是这一节的硬边界：`arr` 对应 C 的数组，长度在构造时确定。**可增长的容器不是原语**，见 §4。

| 名 | 符号 | 参数类型 → 返回 | 语义 | panic |
|---|---|---|---|---|
| `filled` | `nb_filled` | `int, value → arr` | 长度 n 的新数组，每格都是同一个值 | n 为负、n 非 int |
| `len` | `nb_len` | `str \| arr \| rec → int` | str 为字节数，arr 为元素数，rec 为字段数 | 其它类型 |
| `at` | `nb_at` | `str \| arr, int → int \| value` | str → 0..255；arr → 元素 | 越界、负下标、下标非 int、接收者不是 str/arr |
| `set_at` | `nb_set_at` | `arr, int, value → null` | 写数组 | 越界、接收者非 arr |
| `slice` | `nb_slice` | `str \| arr, int, int → str \| arr` | 半开区间，str 与 arr 都支持 | 越界、`from > to` |
| `grow` | `nb_arr_grow` | `arr, int → arr` | 返回长度 `n` 的新数组：前 `len(a)` 个元素照抄，其余为 `null`。语义是纯函数，但实现**可以**在 `a` 的元素区正好位于 arena 顶端时原地延长，省掉复制 | `n < len(a)`、非 arr、`n` 非 int |
| `field` | `nb_field` | `rec, str → value` | 读字段 | 非 rec、键非 str、键不存在 |
| `set_field` | `nb_set_field` | `rec, str, value → null` | **只改已有字段**；字段集在 `record[…]` 时确定 | 非 rec、键非 str、键不存在 |
| `has_field` | `nb_has_field` | `rec, str → int` | 0/1 | 非 rec、键非 str |
| `keys` | `nb_keys` | `rec → arr` | 字段名数组，插入序 | 非 rec |

`rec` 对应 C 的 `struct`：字段集在构造时定死，`set_field` 不能加新键。**动态键的映射不是原语**，用 `std/core/map` 库，见 §4。

**这一列写的是「语言层接受的类型 → 返回的类型」，与绑定里写的角色是两件事。** `|` 表示接受其中任一（消息里写成英文列举：`want str, arr or rec`）；`value` 表示任意类型。

绑定侧一律用 `value`（下一节），所以这一列只决定两样东西：契约，以及 `01` §9.5 那条 panic 文案里的期望类型。

**本节按原语类别列表，模块归属见 §3 顶部的分组表**（例如 `to_float` 归 `std/core/type`，不因为排在这里的「字符串」小节就归 `string`）。

### 原语的参数角色一律写 `value`

`std/core` 的绑定里，原语的参数角色**全部写 `value`**（`rest` 除外），类型检查做在 runtime 内部。

为什么：用 `int` / `str` 这类具体角色等于把类型检查交给 glue，而 glue 只知道自己手里那个**符号字符串**，报出来的消息就是 `nb_filled: want int, got float`——`nb_filled` 用户从没见过。写成 `value` 让原语自己查，消息才能是 `filled: want int, got <type>`（`01` §9.5）。

```nblang
;; std/core/array.mud
let len  = c_bind_func("nb_len",  [value], value);            ;; ✓
let grow = c_bind_func("nb_arr_grow", [value, value], value);  ;; ✓ 类型在 C 里查
```

**这条只管 runtime 原语。** `std/c` 绑的是别人的 C 函数，没法让它自己报 nblang 风格的消息，那里的具体角色是唯一手段，`<who>` 就是符号字符串。

**`record` 的 `field` / `set_field` / `has_field` 是明文豁免**：它们的键必须是 `str` 角色，不能写 `value`。

原因在 `09` §5.13：语法 `p.x` 直接降级成 `nb_field(p, "x", 1)`——键是**编译期常量**，以 `(const char*, int64_t)` 传进去，零开销。runtime 的签名因此是 `(NbVal, const char *key, int64_t klen)`。若绑定写 `value`，键就变成 `NbVal`，与函数签名对不上。

三条路都试过：

| 做法 | 为什么不取 |
|---|---|
| 改 `09` §5.13，让键以 `NbVal` 传 | 字段访问是全语言最热的操作，每次都要造一个 str 值。为了一句报错，给最热路径加开销 |
| 给绑定加专用符号（`nb_field_v` 之类） | 同一操作两个符号、两份检查，只为措辞 |
| **保留 `str` 角色，豁免** | 只影响显式调用 `record.field(p, k)` 时的消息措辞；语法 `p.x` 根本不经过这条路 |

所以这三条消息里会出现 `nb_` 前缀，已在 `01` §9.5 作为例外登记。

### 字符串

**这一节只剩"nblang 写不出来的部分"。** 模板扫描、查找、切分、整数解析、十进制输出全是纯循环，一律用 nblang 写在 `std/core/string` 里（§3.3），runtime 不留符号。

| 名 | 符号 | 参数类型 → 返回 | 语义 | panic |
|---|---|---|---|---|
| `join` | `nb_join` | `arr, str → str` | **元素必须都是 str**，一次分配拼完（唯一的高效字符串构建手段） | 非 arr、元素非 str、分隔符非 str |
| `join_n`（内部） | `nb_join_n` | `arr, int, str → str` | 只连接前 `count` 个元素；`std/core/string` 的 `format` 私有绑定用它，省掉末尾 `array.slice` 的数组分配（v3.50，不导出） | 同 `join`；`count` 非 int 或越界 |
| `character` | `nb_character` | `int → str` | 0..255 的一个字节 | 越界、非 int |
| `from_bytes` | `nb_from_bytes` | `arr, int, int → str` | 半开区间 `[from, to)` 的字节拷进一个新 str；元素必须是 0..255 的 int | 越界、元素越出 0..255、非 arr |
| `parse_float` | `nb_parse_float` | `str → float` | 可选 `-` 与首尾空白，等价 `strtod` | 格式不符、非 str |
| `to_string_float` | `nb_to_string_float` | `float → str` | `%.17g`（最短往返表示是另一个项目，不做） | 非 float |
| `to_float` | `nb_to_float` | `int \| float → float` | int → float | 其它类型 |
| `to_int` | `nb_to_int` | `int \| float → int` | 向零截断 | NaN、±∞、越界、非数值 |

### 系统

| 名 | 符号 | 参数类型 → 返回 | 语义 | panic |
|---|---|---|---|---|
| `file_exists` | `nb_file_exists` | `str → int` | 0/1 | 非 str |
| `read_fd` | `nb_read_fd` | `int, int → str` | 一次 `read(2)`，最多读第二个实参那么多字节；返回实际读到的，`""` 表示 EOF | 非 int、负长度、读失败 |
| `write_fd` | `nb_write_fd` | `int, str → null` | 写文件描述符 | 非 int、写失败 |
| `open` | `nb_open` | `str, int, int → int` | `open(2)`：路径、flags、mode；返回 fd | 非 str、打开失败 |
| `close` | `nb_close` | `int → null` | `close(2)` | 非 int、关闭失败 |
| `isatty` | `nb_isatty` | `int → int` | 0/1 | 非 int |
| `environment` | `nb_environment` | `str → value` | 不存在给 `null` | 非 str |
| `arguments` | `nb_arguments` | `→ arr` | 不含程序名 | — |
| `exit` | `nb_exit` | `int → 不返回` | 退出 | 非 int |
| `panic` | `nb_panic` | `str → 不返回` | 中止 | 非 str |
| `type_of` | `nb_type_of` | `value → str` | 类型名 | — |

### 路径

**没有路径原语。** 模块名字符集受限（`08-modules.md` §1），路径就是 `目录 + "/" + 名字 + ".mud"`，纯字符串拼接即可。早先设想的 `path_join` / `path_normalize` 是被设计掉的，不是推迟——没有 `.`/`..` 段，就没有需要规范化的东西。

## 4. `std/core` 里能有编译器不知道的东西

关键收益：**组合层用 nblang 写，编译器一无所知**。

```nblang
;; std/core/io.mud
;; runtime 符号不是 C 库：不写 c_link，也不写 c_header（声明块已无条件嵌入）

let write_fd  = c_bind_func("nb_write_fd",  [value, value], none);
let to_string = c_bind_func("nb_to_string_float", [value], str);

export write_fd, to_string;
```

**runtime 的符号不是 C 库。** 编译器无条件链接 `nbrt`（并把 `-lnbrt` 写进 `.libs`），把 `runtime/nbrt.h` 的声明块原样嵌进产物，所以 `std/core` 的绑定模块**既不写 `c_link "nbrt"`，也不写 `c_header "nbrt.h"`**。写了 `c_link` 等于宣称"用户可以自己决定要不要 runtime"；写了 `c_header` 则会额外要求 `cc -I runtime`。

```nblang
;; std/core/io.mud（节选，完整形态见 08-modules.md §8）
let string = import("std/core/string");

let write_fd = c_bind_func("nb_write_fd", [int, str], none);

let say   = lmb (let x) { write_fd(1, string.format("{}\n", [x])) };
let print = lmb (let x) { write_fd(1, string.to_string(x)) };

export say, print;
```

`say` 不是内建，是一个普通的 nblang 函数。想把它绑到 `puts`、想让它输出到 fd 2、想让它带时间戳——改 `.mud` 即可，编译器不动。

## 5. 边界

runtime 的 C 实现里**不许有业务逻辑**：只做类型分派、边界检查、syscall 封装。任何能用 nblang 写的组合逻辑放进 `std/core`。

这条是为了守住"编译器 + runtime 小、标准库大"的形状。反过来一旦 runtime 里开始长东西，自举时就必须把那些东西也搬进 nblang，否则 S1 的 fixpoint 无法成立。