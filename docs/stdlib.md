# nblang 标准库参考（`std/core/*`）

所有标准库模块位于 `stage2/std/core/`，使用 `import "std/core/<name>";` 或 `import [ alias: "std/core/<name>" ];` 引入（使用 `tools/nbl.py` 会自动附带 `-I stage2`）。

---

## 一、总览表

| 模块 | 分类 | 一句话职责 |
|---|---|---|
| `std/core/array` | 容器 | 定长数组原语、查询、排序与函数式组合子 |
| `std/core/vec` | 容器 | 可增长分块数组（每块 32 元素），支持 `<\|` 追加 |
| `std/core/map` | 容器 | 哈希映射（查找均摊 O(1)） |
| `std/core/set` | 容器 | 基于 `map<T, int>` 的泛型集合（保持插入序），支持 `<\|` 添加 |
| `std/core/record` | 容器 | 动态记录字段查询、修改与键列表 |
| `std/core/sort` | 容器 | 泛型比较器数组/向量排序 |
| `std/core/string` | 文本与二进制 | 字符串查找、切分、大小写、模板格式化与数值解析 |
| `std/core/bytes` | 文本与二进制 | 紧凑二进制缓冲（1 字节/元素）、大小端读写与 hex 编解码 |
| `std/core/option` | 错误与可空 | `Option<T>` 运行时构造与组合子 |
| `std/core/result` | 错误与可空 | `Result<T, E>`（语法糖 `T!E`）标签联合与组合子 |
| `std/core/type` | 类型与运行时 | 运行时类型查询、谓词与数值转换 |
| `std/core/gc` | 类型与运行时 | 保守标记-清除 GC 的开关、阈值、回收与统计 |
| `std/core/sink` | 流与编排 | `<\|` 写入约定 `Sink<Item>` 的辅助函数 |
| `std/core/source` | 流与编排 | `Source<Item>` 拉取/迭代约定与多种数据源封装 |
| `std/core/wire` | 流与编排 | 强类型内存 FIFO 环形缓冲流 `wire<T>`（`Source` + `Sink`） |
| `std/core/flow` | 流与编排 | 运行时动态编排工作流 `Flow` / `PureFlow` / `IoFlow` |
| `std/core/io` | IO 与系统 | 文件描述符/进程薄绑定、标准流 `Stream` 与读写便利层 |
| `std/core/fs` | IO 与系统 | 文件存在检查、整文件/逐行读写、追加、复制、删除、重命名与大小 |
| `std/core/path` | 工具 | 跨平台路径拼接、目录/文件名/扩展名提取与归一化 |
| `std/core/cli` | 工具 | 极简命令行参数解析（位置参数 / `--flag` / `--key=val`） |
| `std/core/json` | 工具 | JSON 序列化与解析（null / bool / int / float / str / arr / obj） |

---

## 二、分模块说明

### 1. 容器与排序

#### `std/core/array`
定长数组底层原语与常用算法封装（无其他 `std/core` 依赖）。
- **构造与读写**：`filled`、`len`、`at`、`at_opt`、`get_or`、`set_at`、`copy`、`slice`、`concat`、`grow`、`swap`、`fill`
- **查询与统计**：`first`、`last`、`first_opt`、`last_opt`、`min`、`max`、`sum`、`product`、`is_empty`、`index_of`、`last_index_of`、`find_opt`、`find_last_opt`、`find_index`、`contains`、`count`
- **变换与排序**：`reverse`、`reversed`、`unique`、`sort`、`sorted`
- **函数式**：`map_arr`、`filter`、`reduce`、`for_each`、`any`、`all`

#### `std/core/vec`
可增长分块数组，内部布局为 `record[ blocks: arr<arr<T>>, size: int ]`（每块固定 32 元素，扩容只扩块指针数组）。支持 `v <| x` 追加、`for x in v` 只读遍历，以及 `let v = vec<int>.new();` 显式类型构造。
- **构造与容量**：`new`、`from_arr`、`len`、`is_empty`、`reserve`、`clear`、`fill`、`resize`、`clone`、`to_array`
- **增删改查**：`push`、`pop`、`pop_opt`、`get`、`get_opt`、`get_or`、`set`、`first`、`last`、`first_opt`、`last_opt`、`insert_at`、`remove_at`、`extend`、`concat`、`slice`、`swap`
- **算法与统计**：`reverse`、`sort`、`sorted`、`unique`、`min`、`max`、`sum`、`product`、`contains`、`index_of`、`last_index_of`、`count`、`find`、`find_opt`、`find_last_opt`、`find_index`
- **函数式**：`map_vec`、`filter_vec`、`reduce_vec`、`for_each_vec`、`any`、`all`、`filter`、`fold`、`zip`、`take`、`skip`

#### `std/core/map`
泛型/字符串键哈希表，查找均摊 O(1)。
- **基础**：`new`、`from_arrays`、`put`、`put_if_absent`、`get`、`get_opt`、`get_or`、`has`、`remove`、`remove_opt`、`clear`、`clone`、`extend`
- **查询与遍历**：`keys`、`values`、`len`、`is_empty`、`map_values`、`filter_keys`、`for_each`

#### `std/core/set`
基于 `map<T, int>` 的泛型集合（保持插入序），支持 `s <| x` 添加元素。
- **基础**：`new`、`from_arr`、`add`、`has`、`remove`、`len`、`is_empty`、`keys`、`clear`、`clone`、`to_array`
- **集合代数**：`union`、`intersect`、`difference`、`is_subset`、`is_superset`、`equals`
- **遍历**：`filter`、`for_each`

#### `std/core/record`
动态记录操作原语，用于语法 `p.x` / `p.x = v` 无法表达的场景。
- **导出**：`field`、`set_field`、`has_field`、`keys`

#### `std/core/sort`
基于泛型比较器的排序工具（返回新数组；`cmp(a, b) < 0` 表示 `a` 在 `b` 前）。
- **导出**：`sorted_by`、`ints`、`strs`、`floats`、`sorted_vec`

---

### 2. 文本与二进制

#### `std/core/string`
字符串查找、切分、裁剪、字符分类、模板格式化与数值解析。
- **格式化与转换**：`format`、`to_string`、`parse_int`、`parse_float`、`parse_int_opt`、`parse_float_opt`、`character_code`、`character`、`from_bytes`、`bytes`、`chars`、`compare`
- **查找与判断**：`find`、`find_opt`、`rfind`、`rfind_opt`、`contains`、`count`、`starts_with`、`ends_with`、`is_empty`、`byte_at`、`char_at`
- **字符分类**：`is_digit`、`is_alpha`、`is_alnum`、`is_ascii`、`is_lower`、`is_upper`、`is_whitespace`
- **变换与切分**：`join`、`slice`、`split`、`split_once`、`splitn`、`split_at`、`split_whitespace`、`lines`、`trim`、`trim_start`、`trim_end`、`trim_chars`、`trim_start_chars`、`trim_end_chars`、`remove_prefix`、`remove_suffix`、`reverse`、`replace`、`replace_first`、`repeat`、`pad_left`、`pad_right`、`to_upper`、`to_lower`

#### `std/core/bytes`
紧凑二进制缓冲与大小端编解码。复用 GC 管理的 `NbStr`（**1 字节/元素**，零额外 C 堆泄露），与 `io.read_fd` / `io.write_fd` / `fs.read_file` / `fs.write_file` 零拷贝互通。
- **分配与字节操作**：`new`、`fill`、`len`、`get`、`set`、`slice`、`concat`、`from_str`、`to_str`
- **大小端读写**：
  - 小端：`read_u16_le`、`read_u32_le`、`read_u64_le`、`read_f32_le`、`read_f64_le`、`write_u16_le`、`write_u32_le`、`write_u64_le`、`write_f32_le`、`write_f64_le`
  - 大端：`read_u16_be`、`read_u32_be`、`read_u64_be`、`write_u16_be`、`write_u32_be`、`write_u64_be`
- **十六进制**：`to_hex`、`from_hex`

---

### 3. 错误与可空

#### `std/core/option`
`Option<T>` 运行时表示（`some(x)` → `record[has: 1, value: x]`，`none()` → `record[has: 0]`），配合 `?` 与 `??` 运算符使用。
- **构造与判断**：`some`、`none`、`is_some`、`is_none`、`contains`
- **解包**：`unwrap`、`unwrap_or`、`unwrap_or_else`、`expect`
- **组合子**：`map`、`map_or`、`map_or_else`、`filter`、`and_then`、`or_else`、`or_with`、`xor`、`flatten`、`zip`、`to_array`

#### `std/core/result`
`Result<T, E>`（等价类型糖 `T!E`）泛型标签联合与组合子，配合 `?`、`??` 与 `err(e)` 糖使用。
- **构造与判断**：`ok`、`err`、`is_ok`、`is_err`、`contains`
- **解包**：`unwrap`、`unwrap_err`、`unwrap_or`、`unwrap_or_else`、`expect`
- **组合子**：`map`、`map_err`、`map_or`、`map_or_else`、`and_then`、`or_else`、`or_with`、`flatten`、`to_option`、`from_option`、`to_array`

---

### 4. 类型与运行时

#### `std/core/type`
运行时值类型查询、类型谓词与数值转换。
- **导出**：`type_of`、`to_float`、`to_int`、`is_int`、`is_float`、`is_str`、`is_arr`、`is_rec`、`is_null`、`is_function`、`is_num`、`is_handle`

#### `std/core/gc`
保守标记-清除垃圾回收器的控制与统计接口。
- **导出**：`enable`、`disable`、`limit`、`collect`、`on`、`live`、`count`

---

### 5. 流与编排

#### `std/core/sink`
`<|` 写入运算符的 `Sink<Item>` 约定说明与常用容器写入辅助函数。
- **导出**：`push_vec`、`push_set`、`push_stream`

#### `std/core/source`
与 `Sink<Item>` 对称的 `Source<Item>` 拉取/迭代约定（`next: fn(Self)<Option<Item>>`），打通 `for x in src`。
- **Trait 与类型**：`Source`、`RangeSource`、`VecSource`、`ArrSource`、`StrSource`、`StreamLineSource`
- **构造与辅助**：`range`、`range_step`、`from_vec`、`from_arr`、`from_str`、`from_stream`、`next_vec`、`next_arr`、`collect_int`、`collect_lines`

#### `std/core/wire`
强类型内存 FIFO 环形缓冲流 `wire<T>`（`record[ buf: arr<T>, head: int, len: int ]`）。
- 满容自动 2 倍扩容，游标绕回复用槽位；
- 出队时立即将旧槽位清为 `null`，让 GC 及时回收已消费对象；
- 支持 `w <| x` 入队、`wire.next(w)` 与 `for x in w` 按 FIFO 消费。
- **导出**：`Source`、`Sink`、`Wire`、`new`、`push`、`next`、`len`、`is_empty`、`to_array`

#### `std/core/flow`
运行时动态编排工作流 API（与 `flow<Ctx, E>[...]`、`flow<E> { ... }`、`step` 语法糖并存兼容）。
- **`Flow<Ctx, E>`（带 Result 短路）**：`new`、`step`、`step_if`、`map_step`、`map_step_if`、`on_step`、`compose`、`names`、`len`、`run`、`run_trace`
- **`PureFlow<Ctx>`（纯流）**：`pure_new`、`pure_step`、`pure_step_if`、`pure_on_step`、`pure_compose`、`pure_run`、`pure_names`、`pure_len`、`pure_run_trace`
- **`IoFlow<Ctx, In, Out, E>`（预绑定 I/O 流）**：`IoHandle`、`IoFlow`、`empty_read`、`empty_write`、`stream_reader`、`stream_writer`、`io_new`、`bind_in`、`bind_out`、`with_io`、`io_step`、`io_step_if`、`io_map_step`、`io_on_step`、`io_compose`、`io_names`、`io_len`、`io_run`、`io_run_trace`

---

### 6. IO 与系统

#### `std/core/io`
底层系统/进程薄绑定与标准流 `Stream`（通过纯 `record + trait + impl` 实现 `Sink<str>` 与 `Source<str>`）。
- **底层原语**：`read_fd`、`write_fd`、`open`、`close`、`isatty`、`environment`、`arguments`、`executable_path`、`exit`、`panic`
- **标准流与常量**：`STDIN_FD`、`STDOUT_FD`、`STDERR_FD`、`stdin`、`stdout`、`stderr`、`Stream`、`stream`、`stdout_stream`、`stderr_stream`、`Sink`、`Source`
- **便利读写**：`read_byte`、`read_byte_opt`、`read_line`、`read_line_opt`、`read_all`、`write`、`say`、`print`

#### `std/core/fs`
文件系统便利函数。
- **导出**：`file_exists`、`read_file`、`read_file_opt`、`read_lines`、`write_file`、`write_lines`、`append_file`、`copy_file`、`remove_file`、`file_size`、`rename_file`

---

### 7. 工具库

#### `std/core/path`
路径操作工具。
- **导出**：`join`、`dirname`、`basename`、`ext`、`norm`

#### `std/core/cli`
极简命令行参数解析（支持位置参数、`--flag` 布尔开关与 `--key=val` 键值对）。
- **导出**：`Args`、`parse`、`has_flag`、`get_opt`、`get_opt_or`、`pos_count`、`pos_at`

#### `std/core/json`
最小可用 JSON 序列化与解析（支持 `null` / `bool` / `int` / `float` / `str` / `arr` / `obj`）。
- **标签常量与类型**：`J_NULL`、`J_BOOL`、`J_INT`、`J_FLOAT`、`J_STR`、`J_ARR`、`J_OBJ`、`Json`
- **构造与操作**：`jnull`、`jbool`、`jint`、`jfloat`、`jstr`、`jarr`、`jobj`、`escape_str`、`stringify`、`parse`、`obj_get`
