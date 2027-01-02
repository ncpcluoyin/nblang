# NBIR v1 文本格式规范（`nblc -ir`）

NBIR v1 是 nblang 面向手写后端（如 `stage2/nbir.mud` → AT&T x86-64 汇编）的**平坦、纯空格分词、计数器定界**中间表示。

## 1. 词法与解析约定（零词法分析器）

- 假定输入符合标准格式；按 `\n` 拆行，每行严格按单空格 `" "` 切分（`string.split(line, " ")`）即可得到全部 token。
- **不含**引号 `"`、括号 `()`、`[]`、`{}`、逗号 `,`、冒号 `:`、赋值号 `=`、箭头 `->` 或嵌套表达式。
- 所有顶层段和变长指令均带有**显式计数器**，消费端直接按计数循环读行或读参数即可。
- 字符串常量全部放在顶部 `strings` 段并以**十六进制字节串**表示（空串用 `-` 占位），彻底消除空格与转义处理。

## 2. 物理类型与操作数前缀

- **物理类型**：`val`（16B `NbVal`）、`i64`（8B 整数）、`f64`（8B `double`）、`ptr`（8B 指针）。
- **操作数前缀**：
  - `%t0`, `%t1`, …：原降级临时量（`NbVal`）
  - `%f0`, `%f1`, …：展平器生成的临时量
  - `%p0`, `%p1`, …：函数参数（闭包固定 `%p0 ptr %p1 ptr %p2 i64`）
  - `%a0`, `%a1`, …：栈上 `NbVal[size]` 实参数组
  - `@sym`：全局/函数/字符串/外部符号（`@str_0`、`@fn_0`、`@init_main`、`@nb_mod_main`、`@nb_len`）
  - `L0`, `L1`, …：函数内基本块标签
  - `null`：空值字面量

## 3. 顶层结构（固定 5 段）

```text
nbir 1
files <N>
file <id> <name>
...
strings <M>
str @str_<k> <byte_len> <hex_or_dash>
...
globals <G>
global @<name>
...
entry @nb_mod_<entry> <K> @init_0 @init_1 ...
funcs <F>
func @<name> <ret_ty> <nparams> [<p0> <ty0> ...]
temps <ntemps> <nftmps>
argv <nargv> [<a0> <size0> ...]
<指令行...>
end
```

## 4. 指令速查（前缀三地址码：`op dst arg1 arg2 ...`）

| 类别 | 指令格式 | 说明 |
|---|---|---|
| 常量与搬移 | `const.i64 dst <int>` / `const.f64 dst <float>` / `const.str dst @str_k` / `const.null dst` | 加载常量 |
| | `mov dst src` | 拷贝值 |
| 算术/位/比较 | `add\|sub\|mul\|div\|mod\|and\|or\|xor\|shl\|shr dst a b` | 二元算术/位运算 |
| | `eq\|ne\|lt\|le\|gt\|ge\|is\|not_is\|in\|not_in dst a b` | 二元比较 |
| | `neg\|negate\|bitnot\|not\|norm dst x` | 一元运算 |
| | `cast dst <ty> x` | 类型转换/截断 |
| 全局与作用域 | `load_global dst @g` / `store_global @g src` | 读写全局 `NbVal` |
| | `slot_get dst depth idx` / `slot_set depth idx src` | 读写词法作用域槽位 |
| | `scope_new parent slots` / `scope_stack parent slots` / `local_reset ...` | 作用域帧管理 |
| 实参/闭包/调用 | `arity n` / `argv_get dst idx` / `argv_set %aK idx src` | 闭包参数与实参数组 |
| | `closure dst @fn arity` | 构造闭包值 |
| | `call dst callee %aK argc` | 通用闭包调用 |
| | `rcall dst @fn <argc> a0 a1 ...` | 直接调用去装箱/raw 函数 |
| | `dcall dst @c_sym <argc> a0 a1 ...` | 直接调用 runtime / C 符号 |
| | `tcall dst @fn argc` | Trait 静态派发调用 |
| 容器与字段 | `rec_new dst n` / `rec_put rec idx val` / `rec_at dst rec idx` | 记录构造与按槽读 |
| | `field dst rec name` / `set_field rec name val` | 记录字段读写 |
| | `arr_new dst n` / `arr_put arr idx val` / `at dst arr idx` / `set_at dst arr idx val` | 数组读写 |
| | `vec_push vec val` / `wire_push wire val` / `wire_pop dst wire` / `wire_len dst wire` | 向量与环形缓冲流 |
| | `iter_len dst iter` / `iter_at dst iter idx` / `opt_val dst opt` | 迭代与 Option 解包 |
| 控制流与定位 | `label L0` / `jmp L0` / `br_false cond L0` / `br_true cond L0` | 标签与分支 |
| | `br_ge a b L0` / `br_le a n L0` / `br_opt_none opt L0` | 循环快速分支 |
| | `ret val` / `ret_raw @fn` | 函数返回 |
| | `here file_id line col` | 报错位置标记（`--release` 省略） |
