# nblang v4：静态类型、类型集合特化与 GC

状态：v4.0 草案（取代 v3 动态类型语义；旧 stage0/stage1a 保留为冻结参考）

## 1. 目标

nblang v4 是一门**编译到 C + 自动 GC**的静态语言，表面语法保持 Rust 风格
（`let` / `var` / `lmb` / `match` / `record[...]`）。v4 去除 Any/动态类型
兜底：所有值必须有静态类型；推断不出的程序直接报编译错误。旧动态语义只在
`stage0/` 与 `stage1a/` 的冻结实现中保留。

## 2. 语法扩展

### 2.1 类型后缀

类型标注统一写成后缀 `<...>`（等价于 `value<T>`）：

```nblang
let x<int> = 1;
var y<float> = 2.0;

let p = 123<float>;
let q = 1.0e3<int>;

let add = lmb (let a<int,float>, let b<int,float>)<int,float> {
  a + b
};
```

- `let` / `var` 仍必须有初始化表达式。
- `<T>` 是单一固定类型；`<T1,T2,...>` 是有限类型集合，只用于 lambda 形参
  与返回约束。局部绑定不允许类型集合（编译错误）。
- 类型后缀也可出现在表达式后：`expr<T>` 为显式转换（见 §5）。
- `lmb` 后的三种括号块 `()`、`{}`、`<>` 允许任意顺序，每块最多一次；
  AST 统一保存为 `(params, body, ret_types)`。`<>` 一律解释为返回类型集合，
  不是比较运算。

### 2.2 类型语法

```text
Type ::= int | float | str | handle | null
       | arr<Type>
       | map<Type, Type>
       | record[ field: Type, ... ]
       | fn(Type, ...) -> Type
       | Type?
TypeSet ::= < Type (, Type)* >
```

- `T?` 为可空引用：`str?` / `arr<T>?` / `record[...]?` / `fn(...) -> T?` /
  `handle?`；`int?` / `float?` / `null?` 在 parser 直接报错。
- `null` 字面量只能赋给可空引用；`int` / `float` 不允许 null。类型检查器
  支持 nullable 类型节点：非空引用可提升为可空引用，`null` 与 `T?` 统一为
  可空，`T?` 与不相关具体类型产生编译错误。
- 首版禁止异质容器：`arr<T>` / `map<K,V>` 均为同质参数化容器；异质值需要
  后续显式 `enum`/tagged union。

### 2.3 后缀 `<...>` 的消歧

- 声明/参数/`lmb` 的类型位置中 `<...>` 直接按 TypeSet 解析。
- 表达式后缀位置只在尖括号内容完整匹配 Type 语法时按转换解析；否则按
  `<` 比较运算处理。
- 无意义的括号保留为消歧手段：例如 `a < (b) > c` 强制按比较链词法解析
  （仍受原有“禁止链式比较”规则约束，需要拆成 `and`）。
- `>>` 在嵌套类型中按两个 `>` 处理（类型解析器拆分 `>>` token）。

## 3. 类型系统与推断

- 无 Any / 无动态 `unknown` 兜底；编译结束仍未被约束的具体类型是错误。
- 推断：
  1. 字面量类型固定：int/float/str/null（null 由上下文确定可空引用）；
  2. 局部 `let`/`var` 从初始化表达式推断；
  3. 未标注函数从函数体和全部调用点联合推断；
  4. 调用点出现有限多种具体类型时自动泛化为有限类型集合并在调用点特化；
  5. 递归函数一起做约束求解；无法收敛或无法确定参数类型时编译错误，要求
     显式标注；
  6. 显式标注优先并做一致性检查。
- 有限类型集合 `<int,float>` 不是运行期 union：调用点按具体类型生成多个
  单态化实例，实例内部使用裸 C 类型（`int -> int64_t`，`float -> double`），
  不加运行时 tag。当前实现：带类型集合的顶层 lambda 按参数允许集合笛卡尔积
  生成 `fn_<id>` 特化变体（至少 `int`/`float`/`str`），直接调用根据实参静态
  类型选择特化；类型集合实参越界与返回不在集合内为编译错误。
- 泛型函数作为一等值逃逸时，上下文必须能确定具体函数类型；否则编译错误。
  多态递归/无限实例化同样报错。

### 3.1 运算符结果表

```text
+ - * : int×int -> int；任一 float -> float；其他类型错误
/     : int×int -> int（向零截断，除零 panic）；任一 float -> float
%     : int×int -> int
< <= > >= : 数值按 int/float 提升比较 -> int(0/1)；str×str -> int
== != : 同类型标量/引用 -> int；str 按内容；可空引用可与 null 比较
&& || ! : int -> int(0/1)
& | ^ << >> : int×int -> int
```

混合 int/float 按 double 语义；不隐式 float->int。分支/返回多候选按同一
规则合并；无法合并或结果不在声明的返回类型集合内时编译错误。

## 4. 类型标注检查

- 初始化表达式必须与绑定标注一致；
- `var` 赋值必须保持类型；
- 形参标注由调用点实参检查（动态边界做运行期检查）；
- 返回标注检查所有 `return` 与尾表达式；
- 标注错误为编译错误。

## 5. 显式转换

`expr<T>` 按 C 语义处理有效范围内的值，越界/NaN 运行期 panic：

- `int` -> `float`：等价 C `(double)x`（大整数可能丢精度，与 C 一致）；
- `float` -> `int`：向零截断；NaN、±inf、超出 int64 范围 panic
  `cast: float out of int range`；
- 引用类型转换只允许同类型/可空引用检查，不提供任意指针强转；
- 显式转换不参与推断优先级，只强制目标类型。

## 6. GC 运行时

当前实现（stage1b/runtime）：`runtime/nbrt_gc.c` 提供可选的保守标记-清除 GC；
`NB_GC=<大小>` 启动开启或 `std/core/gc.enable()` 运行期开启；默认关闭，
短程序/编译器快路径无 GC 开销。生成 C 通过 `nb_gc_add_globals` 注册模块记录
与顶层全局根，`nb_gc_set_stack_base` 标出主栈上界；GC 扫描对齐后的 C 栈 +
`setjmp` 寄存器、全局根、晚开时的旧 arena 块，对象负载按字保守扫描；清扫释放
不可达对象并回收内存。`std/core/gc` 暴露 enable/limit/collect/on/live/count。
当前堆遍历按对象 kind（STR/ARR/REC/SCOPE/CLOSURE/HANDLE/SHAPE）精确
追踪结构字段与 `NbVal` 子值；BLOB 为原始字节/数值缓冲，不扫描内容；构造器
在半成品阶段先把指针字段置 NULL 再分配，保证 GC 在分配点触发安全。`keys`
字段名数组缓存 `nbx_keycache` 中 `master` 注册为 GC 根。

- 标量裸值不加 tag；对象引用由 GC 管理。
- 堆对象头含 mark bit、类型/布局描述符、大小；描述符由编译器按具体类型
  生成（字段/元素是否引用）。
- GC：stop-the-world 标记-清除起步，栈根保守扫描（Linux SP / Windows TEB），
  堆对象按描述符精确遍历；模块全局与 runtime 根一起扫描。
- `std/gc` 暴露 `enable/limit/collect/stats`；`NBX_GC_STRESS` 每次分配触发
  收集用于测试。
- 长跑测试要求 RSS 平稳；禁止在热路径引入 refcount/write barrier/根表。

## 7. std 与目录

```text
stage0/std/     冻结 stage0 自带 std
stage1a/std/    冻结旧动态 stage1a 自带 std
stage1b/std/    新静态语言 std
stage1b/seed/nblc.c   提交的 C 种子
stage1b/build_seed.py 直接 cc 构建种子
stage1b/bin/nblc(.exe) 构建产物
```

默认模块搜索顺序：显式 `-I`（按序）→ 编译器可执行文件所在 stage 根（若
位于 `<stage>/bin/` 取父目录）→ `<stage>/std` → 入口目录 → `<入口目录>/lib`
→ `NBLANG_PATH`。搜索路径确定性，不依赖 cwd，不使用文件系统 glob。

C 种子构建：

```sh
python stage1b/build_seed.py
# 或直接：
cc -std=c11 -O2 stage1b/seed/nblc.c runtime/nbrt_*.c -lm -o stage1b/bin/nblc
```

引导链：

```text
committed C seed -> seed binary -> stage1b source -> C -> stage1b mainline -> self
```

首版过渡允许 stage1b 编译器源码暂用旧语法由旧编译器生成第一份 C 种子；
之后不再依赖 stage0 Python。


## 8. 静态库输出

`nblc --lib -o foo.c` 编译入口模块及其依赖但不生成 `main`，同时生成 `foo.h`：

- `void nb_lib_init(void)`：幂等初始化全部模块并注册 GC 根；
- 对入口模块每个 export：`NbVal nb_lib_get_<name>(void)` 与
  `NbVal nb_lib_call_<name>(NbVal *argv, int64_t argc)`（boxed runtime ABI）。
- 对单类型 `int`/`float` 标注的导出 lambda 额外生成裸标量 ABI：
  `int64_t/double nb_lib_typed_<name>(int64_t/double ...);`（内部装箱调用
  后解箱返回）。
- `build.py --static-lib foo.mud -o build/libfoo.a`：生成 C/头文件，编译
  库对象与 runtime 对象并 `ar rcs` 成静态库；调用方链接该 `.a` 并包含
  `nbrt.h`，先调 `nb_startup` 再调 `nb_lib_init`。
- `tests/v4` 的 static_lib 用例验证 C 调用方链接静态库并调用导出函数。
