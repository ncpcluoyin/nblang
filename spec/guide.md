# nblang v4 上手指南

这份指南面向**当前 v4 静态语言**（`stage2` 编译器、Library Syntax 1.0）。
冻结规范在 `00`–`12`，语法冻结清单见 `docs/syntax-freeze.md`；这份只回答
"我想干什么，怎么写"。

> 旧版动态写法（无类型标注）仍由冻结的 `stage0` / `stage1b` 兼容，但**新代码
> 一律使用 v4 静态语法**。v4 默认 `strict = 2`：入口、非 std 模块和 std 模块
> 都做严格类型检查；`--loose` 只用于运行旧回归，不是推荐写法。

---

## 0. 当前状态与三分钟上手

当前主线：

- **编译器**：`stage2/` 用 v4 新语法重写并通过自举 fixpoint；旧的
  `stage0` 是冻结锚点，`stage1b` 是旧语法自举编译器（其 `std/` 已冻结）。
- **类型系统**：静态类型、默认严格检查、显式泛型、类型集约束、类型别名、
  枚举、名义 newtype、`Option<T>` / `Result<T,E>`、可空引用 `T?`；
  **没有 Any / 动态回退**（仅保留历史 `--loose` 兼容）。
- **运行时**：默认启用 GC（保守非移动 mark-sweep，stop-the-world，
  默认阈值 64MB），`NB_GC=0` / `gc.disable()` / `gc.limit(0)` 是逃生口。
- **语法**：Library Syntax 1.0 已冻结；后续只做兼容增量或严重 bug 修复，
  新增 std 函数追加在文件末尾。
- **单态化**：显式泛型/有限标量类型集/命名类型集/concept、调用点标量推断、
  单调用点都会生成去装箱标量专用版本；容器/record 泛型与完整运行时去装箱
  仍在演进，通用回退仍是 NbVal 擦除表示。
- **标准库**：`std/core` 13 个模块：`array/fs/gc/io/map/option/record/result/
  set/sort/string/type/vec`。

最小程序：

```nblang
let io = import("std/core/io");

let main = lmb ()<int> {
  io.say("hello");
  0
};

export main;
```

- 每个 `.mud` 是独立模块，入口是可达模块中唯一导出的 `main`；
- 顶层语句是模块初始化，只建绑定，不在这里做 IO 或长循环；
- `import("...")` 只能出现在顶层 `let x = import("...");` 右侧；
- 模块内可直接用短名，外部通过 `io.say` 这种模块字段调用；
- 语言没有"内置函数"，常用能力都在 `std/core/*`。

当前推荐构建/验证命令：

```sh
# 构建 stage2 自举编译器到 stage2/bin/nblc1(.exe)
python3 tests/bootstrap_new.py

# 用 stage2 编译并运行一个 v4 程序
python3 build.py hello.mud --nblc stage2/bin/nblc1.exe -o build/hello --run

# 只做前端检查（默认 strict）
./stage2/bin/nblc1.exe hello.mud -I stage2 -c

# 回归
python3 tests/v4/run.py stage2/bin/nblc1.exe
python3 tests/run.py --nblc stage2/bin/nblc1.exe
python3 tools/check_static.py
```

Windows 上编译器/产物带 `.exe`；`build.py` 不带 `--nblc` 时默认仍是冻结的
`stage0/nblc.py`，写 v4 代码要显式指定 `stage2` 编译器。

---

## 1. 值与静态类型

```nblang
42              -7              0x1F
1.5             -2.5e-3
"hello"         "带 \n 转义的\t文本"
null

[1, 2, 3]                      ;; arr<int>，定长
record[ x: 1, y: "a" ]         ;; record[x:int, y:str]，字段集定死
lmb (let n<int>)<int> { n * 2 } ;; 函数值
```

核心类型写法：

| 写法 | 含义 |
|---|---|
| `int` / `float` / `str` / `null` | 标量与空值 |
| `arr<T>` | 定长数组，元素同构 |
| `vec<T>` | 可增长向量（库类型，按 record 形状展开） |
| `map<K,V>` | 键值映射（库类型，键/值同构） |
| `record[a: int, b: str]` | 结构化记录类型 |
| `fn(A, B) -> C` | 函数类型 |
| `Option<T>` | 内建静态值类型（有值/无值） |
| `T?` | 可空引用（只能用于引用类型，如 `Node?`） |
| `Result<T,E>` | `std/core/result` 的泛型枚举 |
| `Name` / `Name<T>` | 类型别名、枚举、newtype 实例 |

- **所有复合值都是引用**：`let b = a;` 后 `b` 和 `a` 指向同一数组/记录/vec；
  改一个另一个也变。标量值是立即数。
- `Option<T>` 是值类型，与可空引用 `T?` 不同；`int?` 是非法的。
- 容器要求元素同构；v4 第一版**不做异构容器**（没有 Any / dyn）。
- 静态检查发现类型不匹配是**编译错误**（如 `type mismatch`、`invalid cast`），
  不是运行期 panic。

### 类型标注与显式转换

```nblang
let a<int> = 1;
let b<float> = 123<float>;     ;; 显式 cast
let c = 1.0e3<int>;            ;; cast 到 int
let d<int> = 7.9<int>;         ;; float -> int 按 C 语义截断
let e<float> = (a)<float>;     ;; int -> float

let x = 5;
let y<float> = (x)<float>;
```

- `expr<T>` 是 v4 显式类型转换（不是调用泛型时的类型实参）；
  只有类型转换合法的源/目标才通过检查，否则报 `invalid cast`；
- int↔float 按 C 语义转换；越界或 NaN 转 int 在运行期 panic
  （`cast: float out of int range`）；
- 标注 `let x<int> = ...` 在绑定处固定类型；`var` 绑定也不能改变类型。

---

## 2. 绑定与作用域

```nblang
let limit = 100;      ;; 只读，再赋值 panic
var i = 0;            ;; 可写
i = i + 1;            ;; 没有 +=、没有 ++/--
```

- `let` 只冻结**绑定**，不冻结内容：

```nblang
let p = record[ x: 1 ];
p.x = 5;              ;; 合法
p = record[ x: 2 ];   ;; panic: immutable: p
```

- 赋值目标只有三种：名字 `x`、字段 `p.f`、下标 `a[i]`；链必须从名字出发，
  `f().x = 1` 不合法。
- 同一作用域不能重名，要遮蔽就开新块 `{ ... }`；
- 右侧可以引用自己，所以递归可直接写：

```nblang
let fact = lmb (let n<int>)<int> {
  if n < 1 { 1 } else { n * fact(n - 1) }
};
```

- `if` 的条件必须是 `int`（`1` 真 / `0` 假）；比较、逻辑运算产生 `int`：
  `a < b`、`a == b`、`a != b`、`a and b`、`a or b`、`not a`。
- **可空引用比较必须用 `is null` / `is not null`**，对引用用 `==`/`!=`
  会触发 `panic: use is`；int/str 比较用 `==`/`!=`。

---

## 3. 函数与泛型

函数只有 `lmb` 一种写法：

```nblang
let add = lmb (let a<int>, let b<int>)<int> {
  a + b
};

let noop = lmb ()<null> { null };
let countdown = lmb (var n<int>)<int> {
  while n > 0 { n = n - 1 };
  n
};
```

- 参数必须写 `let` / `var`，建议始终写类型；
- 返回类型写在参数列表后的 `<...>`；`<int,float>` 形式表示**有限类型集合**
  （见下），单类型就是普通返回类型；
- 块的值是最后一条不带分号的表达式；带分号表示丢弃；
- `return` 可提前返回；没有重载、没有尾调用优化，深递归会爆栈。

类型集合与显式泛型：

```nblang
;; T 只能是 int 或 float；调用点按实参类型特化
let add_gen = lmb<T: <int,float>>(let a<T>, let b<T>)<T> {
  a + b
};

;; 无界显式泛型；调用时可显式给类型实参
let id = lmb<T>(let x<T>)<T> { x };
let a = id<int>(5);

;; 命名类型集约束
type Numeric = <int,float>;
let add_num = lmb<T: Numeric>(let a<T>, let b<T>)<T> { a + b };
```

- `<T1,T2>` = 有限允许类型集合；上限/约束写在泛型参数 `T: <int,float>` 或
  `T: Numeric` 上；
- 大写名字是泛型类型变量；`lmb<T>` 的 `<>` 与参数 `()`、返回 `<>`、
  函数体 `{}` 在语法上可按任意顺序排列；
- 显式调用类型实参：`f<int, str>(x)`；
- 单态化：标量实参的显式/约束泛型会生成专用版本（int/float/str），
  容器/record 泛型目前仍走通用擦除回退，完整去装箱是后续工作。

闭包捕获是引用；循环里要固定值，每轮开新块：

```nblang
let vec = import("std/core/vec");
let fs = vec.new();
for let v in [1, 2, 3] {
  {
    let j = v;
    vec.push(fs, lmb ()<int> { j })
  }
}
vec.get(fs, 0)(); vec.get(fs, 1)();     ;; 1, 2
```

---

## 4. 控制流

```nblang
if n < 0 { say("负") } else { say("非负") }

if a { 1 } else if b { 2 } else { 3 }     ;; if 是表达式

var i = 0;
while i < 10 {
  say(i);
  i = i + 1
}

for let v in [10, 20, 30] { say(v) }     ;; arr 元素
for let ch in "abc" { say(ch) }          ;; str 字节，每轮 int
for let k in m { say(k) }                ;; map 键（插入序）
for let x in v { say(x) }                ;; vec 元素
```

- `break` / `continue` 只作用于最近循环，没有标签 break；要跳出两层用函数
  `return`。
- `defer expr;` 是块作用域清理糖：按 LIFO 在当前块正常结束、`return`、
  `break`、`continue` 离开前执行；`defer` 是保留字：

```nblang
let f = lmb ()<int> {
  defer io.say("bye");
  io.say("body");
  7
};                                  ;; 输出 body 再 bye，返回 7
```

- 管道 `|>` 低优先级左结合：`x |> f` => `f(x)`，`x |> f(a)` => `f(x, a)`。
- UFCS 糖：当 `f` 是本模块顶层绑定且接收者不是 import 模块别名时，
  `x.f(args)` => `f(x, args)`；`x.f<T>(args)` => `f<T>(x, args)`。
  它只是语法糖，没有方法定义/重载/动态分派；`mod.f(...)` 仍是模块调用。

---

## 5. 数组、vec、map、set、sort

### 数组

```nblang
let array = import("std/core/array");

let a = [10, 20, 30];
a[0]                       ;; 10
a[1] = 99;                 ;; 可写
array.len(a)               ;; 3
array.slice(a, 1, 3)       ;; 新数组
array.filled(4, 0)         ;; [0,0,0,0]
let b<arr<int>> = array.grow(a, 5);   ;; 复制到长度 5 的新数组
```

数组定长；可增长用 `vec`。

```nblang
let vec = import("std/core/vec");
let v<vec<int>> = vec.new();
vec.push(v, 1);
io.say(vec.get(v, 0));
io.say(vec.len(v));
let xs<arr<int>> = vec.to_array(v);
let v2<vec<int>> = vec.from_arr(xs);   ;; 数组转 vec
vec.reserve(v, 10000);
```

`array` / `vec` 还支持 `map_arr/map_vec`、`filter/filter_vec`、
`reduce/reduce_vec`、`for_each/for_each_vec`、`any/all`、`find_index`
（返回下标，未找到 -1）等函数式辅助。

### map

```nblang
let map = import("std/core/map");

let m = map.new();
map.put(m, "x", 1);
map.put(m, "y", 2);
map.get(m, "x")            ;; 1；不存在给 null
map.get_or(m, "z", 0)      ;; 0
map.has(m, "x")            ;; 1/0
map.len(m)                 ;; 2
let ks<arr<str>> = map.keys(m);     ;; 插入序
let vals = map.values(m);
let opt = map.get_opt(m, "x");       ;; Option<int>
let m2 = map.from_arrays(ks, [10, 20]); ;; 长度不一致会 panic
```

`map` 的键类型 `K` 是泛型：str 键走 FNV-1a，int 键走乘法哈希，其他类型
仍有线性比较慢路径。新增函数：`map_values(m, f)`、`filter_keys(m, pred)`、
`for_each(m, f)`。

### set 与 sort

```nblang
let set = import("std/core/set");
let sort = import("std/core/sort");

let s = set.from_arr([1, 2, 3]);
set.add(s, 4);
set.has(s, 2);                    ;; 1
set.filter(s, lmb (let x<int>)<int> { if x % 2 == 0 { 1 } else { 0 } });
set.union(s, other);              ;; 新集合
let arr = set.to_array(s);        ;; 插入序

let sorted<arr<int>> = sort.sorted_by([3, 1, 2], lmb (let a<int>, let b<int>)<int> {
  if a < b { -1 } else { if a > b { 1 } else { 0 } }
});
let ints = sort.ints([3, 1, 2]);   ;; 升序 int 数组
let strs = sort.strs(["b", "a"]);
let vec_sorted = sort.sorted_vec(v, cmp);  ;; 返回新 vec，不改输入
```

`sort.sorted_by` 是稳定自底向上归并排序，返回新数组，不修改输入。

### 记录

```nblang
let p = record[ x: 1, y: 2 ];
p.x                    ;; 取
p.x = 10;              ;; 改已有字段
p.z = 1;               ;; panic: 字段集定死，不能加
```

记录没有名义类型身份，类型是字段名 → 类型的结构形状；动态键用 `map`。
需要名义区分用 `type UserId = new int;` 或枚举。

---

## 6. enum 与 match

stage2 支持顶层 `enum`（显式整数 tag 的变体联合）：

```nblang
enum Shape {
  Circle = 0 { radius: int },
  Square = 1 { side: int },
}
```

- 运行时表示是 record：隐式首字段 `k: int`（值等于声明的 tag）加变体字段；
- 构造用普通 record 字面量，`k` 为可静态求值的整数常量，字段名/顺序需匹配
  某个变体：

```nblang
let c<Shape> = record[k: 0, radius: 3];
let s<Shape> = record[k: 1, side: 4];
```

- 通过 `if c.k == 0 { c.radius } else { ... }` 做标签收窄；未收窄访问变体
  专有字段会报 `record has no field`；错误 tag/字段形状报 `type mismatch`；
- 泛型 enum：`enum Maybe<T> { None = 0 { }, Some = 1 { value: T } }`，
  使用 `Maybe<int>`；支持递归泛型枚举；
- `match` 对 enum 按整数 tag 匹配，`_` 通配；无 `_` 时必须覆盖所有变体，
  否则编译错误 `non-exhaustive enum match (missing tag N)`：

```nblang
let describe = lmb (let c<Shape>)<int> {
  match c {
    0 -> c.radius,
    1 -> c.side
  }
};

let v<int> = 3;
let n = match v {
  0 -> 10,
  _ -> 20
};
```

- 模式只有字面量（int/float/str）、`null`、`_`；模式不引入绑定名；
  普通 `match` 一个都不中时给 `null`，因此非枚举场景建议写 `_` 兜底。

---

## 7. Option / Result / 可空引用 / `?`

```nblang
let option = import("std/core/option");
let result = import("std/core/result");

let o<Option<int>> = option.some(5);
let n<Option<int>> = option.none();
option.is_some(o);               ;; 1
option.unwrap_or(o, 0);          ;; 5
option.map(o, lmb (let x<int>)<int> { x + 1 });
option.to_array(o);              ;; arr<int>

let r<Result<int,str>> = result.ok<int,str>(7);
let e<Result<int,str>> = result.err<int,str>("bad");
result.is_ok(r);                 ;; 1
result.unwrap_or(e, 0);          ;; 0
result.map(r, lmb (let x<int>)<str> { str.format("v={}", [x]) });
result.and_then(r, lmb (let x<int>)<Result<int,str>> { result.ok<int,str>(x + 1) });
```

- `Option<T>` 内建静态值类型，运行时形状是 `record[has:1,value:x]` /
  `record[has:0]`；`some/none/is_some/is_none/unwrap/expect/map/map_or/
  and_then/or_else/or_with/xor/flatten/to_array/filter/zip` 等均在
  `std/core/option`；
- `Result<T,E>` 是泛型 enum（`ok`/`err`），组合子含 `unwrap/expect/
  unwrap_err/unwrap_or/unwrap_or_else/map/map_err/and_then/or_else/or_with/
  map_or/map_or_else/to_option/from_option/to_array/contains/flatten`；
- 可空引用 `T?` 只能用 `is null` / `is not null` 判断；`if x is not null { ... }`
  在块内收窄非空；
- **`?` 错误传播**只允许出现在返回 `Result<T,E>` 或 `Option<T>` 的函数里
  （也识别同文件 `type Res = Result<...>;` 别名）：

```nblang
let use = lmb (let x<int>)<Result<int,str>> {
  defer io.say("cleanup");
  let v<int> = src(x)?;           ;; Err 时在同一个 Result 中提前返回
  result.ok<int,str>(v + 1)
};
```

- Result/Option 的 `unwrap`/`expect` 失败会 panic（`Result: ...` /
  `Option: ...` 文案，按模块规范）；`?` 则走早返回，不 panic。

---

## 8. 字符串与输入

```nblang
let string = import("std/core/string");

str.format("{}: want {} got {}", [what, want, got])
str.join(["a", "b", "c"], "-")
str.split("a,b,c", ",")
str.find("hello", "ll", 0)        ;; 2，找不到 -1
str.find_opt("hello", "ll");      ;; Option<int>
str.slice("hello", 1, 3)          ;; "el"
str.to_string(42)                 ;; "42"
str.parse_int_opt("42")           ;; Option<int>
str.compare("a", "b")             ;; -1/0/1，字节序
```

- 字符串不可变；拼接用 `format` 或 `join`，长串先 `vec` 攒再 `join` 避免
  O(n²)；
- 长度/下标按**字节**；`s[i]` / `array.len(s)` 给 int；中文字符占 3 字节；
- 没有 Unicode 解码；`str.character_code(c)` / `str.character(n)` 处理单字节；
- 逐字节遍历：`for let b in s { ... }`，每轮是 int；
- `std/core/string` 还提供 `trim/trim_chars/trim_start/trim_end/replace/
  repeat/is_empty/pad_left/pad_right/to_upper/to_lower/starts_with/ends_with/
  split_at/split_once/splitn/split_whitespace/lines/chars/bytes/contains/count/
  rfind/rfind_opt/remove_prefix/remove_suffix` 等。

读输入：

```nblang
let io = import("std/core/io");
let fs = import("std/core/fs");

let src = fs.read_file("a.mud");
let opt<Option<str>> = fs.read_file_opt("a.mud");
let line<Option<str>> = io.read_line_opt(io.stdin);
let all = io.read_all(io.stdin);
let one<Option<int>> = io.read_byte_opt(io.stdin);
let chunk = io.read_fd(io.stdin, 4096);
```

- `fs.read_file` 打不开会 panic；`fs.read_file_opt` 返回 Option；
- `io.read_line` 返回 `str?`（EOF 为 null），`io.read_byte` 返回 `int?`；
- `fs.read_lines(path)` 返回 `arr<str>`；`fs.write_lines`、`fs.append_file`、
  `fs.copy_file`、`fs.remove_file`、`fs.rename_file`、`fs.file_size` 可用。

---

## 9. 类型别名、newtype、约束

```nblang
type Point = record[x: int, y: int];
type Pair<A, B> = record[first: A, second: B];
type NumPair<A, B: <int,float>> = record[a: A, b: B];
type Numeric = <int,float>;
type List<T> = record[value: T, next: List<T>?];

type UserId = new int;                   ;; 名义新类型
let u<UserId> = 5<UserId>;
let raw<int> = u<int>;                   ;; newtype 显式解包

type Box<T> = new record[value: T];
let b<Box<int>> = record[value: 1]<Box<int>>;
```

- 类型别名静态擦除，不产生运行时结构；支持递归别名与泛型递归别名（先建
  占位再回填）；
- 泛型参数可带类型集约束，实例化时检查实参；
- newtype 与底层类型**名义不同**，赋值/传参需要显式 cast；相同 newtype 的
  数值/字符串支持算术、一元负号、比较，结果保持新类型；与底层混用报错；
- 运行时 newtype 表示与底层一致（擦除）。

`export` 名单可导出普通绑定和顶层类型/枚举名：

```nblang
export main, Point, Shape;
```

类型名不会成为模块记录的运行时字段，只通过导出校验。

---

## 10. 模块与 FFI

```nblang
;; lib/vec.mud
let array = import("std/core/array");

let new = lmb ()<vec<int>> { ... };
export new, push;
```

```nblang
;; main.mud
let vec = import("vec");
let v = vec.new();
export main;
```

- 一个文件一个模块，模块名是字符串；`import` 只能顶层 `let` 右侧、参数是
  字符串字面量；
- 顶层语句是初始化，只建绑定；
- 同名不同文件是编译错误；循环 import 报错；
- `export` 每模块最多一条，可列绑定和类型名。

### 绑定 C 库

```nblang
c_header "zlib.h";
c_link "z";

let crc32 = c_bind_func("crc32", [int, str], int);
let tm_year = c_bind_field("struct tm", "tm_year", int);
let tm_set_mon = c_bind_field_set("struct tm", "tm_mon", int);
let tm_alloc = c_bind_alloc("struct tm");
```

参数角色：`int`、`float`、`str`（长度）、`cstr`（NUL 结尾）、`handle`、
`out_bytes`、`out_buf`、`int_ptr`、`float_ptr`、`value`、`rest`。
返回角色：`int`、`float`、`str`、`handle`、`handle!`、`status`、`bytes`、
`none`、`value`。

- `c_bind_*` 的静态类型由角色表决定，c_bind 绑定普通表达式，任何模块/位置
  都能写；
- 结构体没有按值类型，统一通过 `handle` + `c_bind_field/alloc` 间接操作；
- 不支持结构体按值、union、位域、变参 C 函数、函数指针、单精度；
- 绑定 runtime 的 `nb_*` 符号不写 `c_link`/`c_header`，编译器自动链接
  `nbrt`；内部运行时辅助符号统一 `nbx_*`。

---

## 11. 内存与 GC

v4 默认启用 GC（不需要手动 `arena` 管理）：

- 保守、非移动、stop-the-world mark-sweep；
- 根：C 栈（从 `nb_gc_set_stack_base(&argc)` 起扫）、注册的全局根
  （`nb_gc_add_globals`）、运行时内部根；堆对象由分配记录表跟踪；
- 默认基础阈值 64MB，默认自适应放宽到 `max(64MB, live/2)`；显式
  `NB_GC=<bytes>` / `gc.limit(n)` 使用固定阈值（如 `NB_GC=8M`）；
  `NB_GC=stress` 每次分配都触发收集用于压力测试；
- 逃生命令/程序内开关：`NB_GC=0` / `off`、`gc.limit(0)`、`gc.disable()`；
  `gc.enable()` 或 `gc.limit(-1)` 重新开启；
- 程序内监控：`gc.on()`、`gc.collect()`、`gc.live()`（字节）、`gc.count()`；
- 性能基准脚本（`tools/bench.py`、`tests/perf.py`）子进程默认
  `NB_GC=0`；这不是语言默认路径。

注意：GC 不做移动/压缩、没有 finalizer/弱引用/线程/增量/分代；`--lib`
静态库模式目前不设置栈基址，GC 栈扫描不完整，因此对 `--lib` 产物不要依赖
GC 回收。stage0 生成的旧二进制也不会启用 GC 收集（未注册栈基址），验证
GC 行为请用 stage2（或 stage1b）生成的程序。

---

## 12. 会编译失败 / 会 panic 的常见情况

编译期（退出码 1，不生成 C）：

| 现象 | 原因 |
|---|---|
| `type mismatch` | 标注、传参、返回、容器元素或泛型约束不匹配 |
| `invalid cast` | `expr<T>` 的源/目标类型之间不能转换 |
| `record has no field` | 记录不存在该字段，或枚举未做 tag 收窄访问变体专有字段 |
| `non-exhaustive enum match` | 枚举 match 未覆盖所有 tag 且没有 `_` |
| `'?' requires ... Result or Option` | `?` 所在函数返回类型不是 Result/Option（或其别名） |
| `defer is only allowed inside a block` | 顶层写了 defer |
| `unbound: x` / `duplicate binding: x` | 未声明 / 同作用域重名 |
| `reserved keyword ...` | 用了保留字当名字（含 `defer`/`enum`/`type`/`record`） |
| `no entry` / `ambiguous entry` | 可达模块没有或有多个导出 main |

运行期（panic，打印 `panic: 文件:行:列: 消息`，退出码 2）：

| 现象 | 原因 |
|---|---|
| `immutable: x` | 给 `let` 绑定赋值 |
| `uninitialized: x` | 读到未初始化槽位 |
| `index out of range` / `slice: out of range` | 数组/字符串越界、slice 非法 |
| `no such field` / `not a function` / `arity: want ...` | 运行期动态形状/调用错误 |
| `condition must be int` | 条件给了 float/str/null |
| `use is` / `is needs reference values` | 引用比较用了 `==`，或标量用了 `is` |
| `div by zero` | 整数除零 |
| `cast: float out of int range` | float→int 越界或 NaN |
| `embedded nul` / `closed handle` / `null handle` / `null str` | FFI 路径错误 |
| `vec: index out of range` / `vec: pop from empty` | vec 越界或空 pop |
| `panic(msg)` | 显式调用 `panic`（std 模块按 `<模块>: <说明>` 约定） |

`panic`/`expect`/`unwrap` 是运行期失败；静态类型检查能发现的问题应在编译期
解决，不要依赖运行期 panic。

---

## 13. 高频写法与别这么写

```nblang
;; 一行别名
let say = io.say;
let format = string.format;

;; 先用静态类型把值固定住
let buf<vec<str>> = vec.new();
vec.push(buf, "a");
vec.push(buf, "b");
let out = string.join(vec.to_array(buf), "");

;; 提前退出靠 if + return
let check = lmb (let x<int>)<int> {
  if x < 0 { return 0 };
  x
};

;; 可空引用用 is null / is not null
let f = lmb (let p<Node?>)<int> {
  if p is null { return 0 };
  p.value
};

;; 有名字的多字段临时值用 record
let pos = record[ line: 1, col: 1 ];
pos.line = pos.line + 1;

;; 类型判断用 type.is_*（返回 int）
if ty.is_str(x) == 1 { ... }
```

| 别写 | 因为 |
|---|---|
| `let x = 1;` 然后 `x = 2;` | `x` 是 `let`，用 `var` 才可写；且无 `+=`/`++` |
| `let b = a; b.x = 1;` 却希望 `a` 不变 | 复合值是引用，改的是同一对象 |
| `a == null`（引用） | 必须用 `a is null` / `a is not null` |
| `"x"<int>` 或越界 float→int | 非法 cast / 运行期 `cast: float out of int range` |
| `record[k: 1]` 当普通 record 用 | 它是 enum 变体的运行时形状；普通 record 字段用名字 |
| `x.f()` 当方法重载 | 只是 UFCS 糖：`f` 必须是本模块顶层绑定，没有方法/重载分派 |
| 写 `let p = record[x: 1]; p.y = 2;` | 记录字段集定死，新字段用新 record 或 map |
| `int?` | 可空只允许引用类型；可选值用 `Option<int>` |
| 容器放不同类型 | v4 第一版禁止异构容器，没有 Any |
| 参数省略 `let`/`var` | 语言不允许，名字必须由 `let`/`var` 引入 |
| 在函数里 `import` | 只允许顶层 `let` 右侧 |
| `s[0] == "a"` | `s[0]` 是 int；写 `s[0] == 97` |
| 直接读 `v.blocks` / `v.size` | vec 内部字段，用 `vec.get/len/push` |
| 依赖 `--loose` 写新代码 | `--loose` 只用于旧兼容；v4 默认 strict |

---

## 14. 已知边界（当前阶段）

- 语法已冻结在 `docs/syntax-freeze.md`（Library Syntax 1.0）；新能力优先
  通过 std 末尾追加函数或内部实现提供；
- traits/protocols/方法重载、关联类型、`dyn Trait` 未实现；UFCS 是语法糖；
- 单态化目前覆盖标量类型集/概念约束/调用点标量推断和单调用点，泛型
  record/容器实例尚未完整去装箱，运行时多数值仍是 `NbVal` 擦除表示；
- 异构容器、`Any`、反射字段访问不在 v4 第一版；
- GC 是基础可用级保守 mark-sweep（默认开启），不是分代/并发/压缩 GC；
- `stage1b` 的 `std/` 已冻结以兼容旧回归；新标准库工作在 `stage2/std/`；
- 旧 `spec/00`–`10` 记录的是历史 stage0 语义与接口，v4 静态语法/类型/
  GC 以 `spec/11-types.md`、`spec/12-v4-static.md`、`docs/syntax-freeze.md`
  和本指南为准。
