# 多文件项目组织

这份是约定，不冻结。原则只有一条：**目录结构要直接决定 `import` 里写什么**。

## 1. 一个完整项目

```
proj/
├── main.mud                 入口：唯一导出 main 的模块
├── lib/                     自己的库（默认搜索路径）
│   ├── lexer.mud
│   ├── ast.mud
│   └── parse/
│       ├── expr.mud
│       └── stmt.mud
├── std/                     随语言走的标准库（只有编译器项目才有）
│   ├── core/
│   │   ├── io.mud
│   │   ├── fs.mud
│   │   ├── string.mud
│   │   └── vec.mud
│   └── c/
│       └── zlib.mud         例：FFI 绑定（不是语言要求这么做，只是好找）
├── test/
│   ├── lexer_test.mud
│   └── parser_test.mud
├── data/                    运行时读的数据，不是代码
├── vendor/                  第三方代码，通过 -I 加进搜索路径
├── build/                   产物，不入版本库
└── Makefile
```

## 2. 模块与文件一一对应

- **一个模块 = 一个文件**，文件名就是模块名。没有 `index.mud`、没有 `mod.mud`——它们会让"这个名字对应哪个文件"需要规则。
- **子目录就是名字前缀**：`lib/parse/expr.mud` 的模块名是 `"parse/expr"`。
- **目录深度建议不超过两层**。超过通常说明这个模块该拆或者该合。

## 3. 搜索路径决定 import 写法

搜索顺序（**先命中者胜**）：`-I` 给的目录、入口文件所在目录、`<入口目录>/lib`、`$NBLANG_PATH` 里的目录（按先后顺序）。

`-I` 排最前：显式覆盖应当赢过隐式默认。

所以 `lib/lexer.mud` 可以直接写短名：

```nblang
let lexer = import("lexer");     ;; 找 lib/lexer.mud
let expr  = import("parse/expr"); ;; 找 lib/parse/expr.mud
```

而 `std` 在哪由环境决定：

```sh
nblc main.mud -I /usr/local/nblang -o prog
```

**不要写 `import("lib/lexer")`。** 那会把目录布局钉死在源码里，以后想挪文件就成了改 API。

## 4. 一个项目可以有多个可执行文件

`nblc` 从给定的文件出发只编译**可达**模块，而入口是"可达模块中唯一导出 `main` 的那个"。所以：

```
proj/
├── tool_a.mud       export main;
├── tool_b.mud       export main;
└── lib/…
```

```sh
nblc tool_a.mud -I lib -o build/a     ;; 可达集合里只有 tool_a 的 main
nblc tool_b.mud -I lib -o build/b     ;; 同理
```

只要 `tool_a` 与 `tool_b` **不互相 import**，两者都不会进对方的可达集合，因此不会触发 `ambiguous entry`。

## 5. 依赖方向

**分层，不许反向。**

```
main  →  parser  →  lexer  →  ast
  ↓        ↓         ↓        ↓
        std/core（io / fs / string / vec / map）
```

- `lib/` 里的模块只能 import 同层或更底层的模块。
- 谁都不 import `main.mud`——它不是模块，只是入口。
- 成环是编译错误，但即使能编也别写：初始化顺序会被环拖成一团。

## 6. 命名

| 对象 | 规则 |
|---|---|
| 文件 | `snake_case.mud` |
| 模块内的名字 | 短：`push`、`len`、`parse` |
| 跨模块引用 | 靠记录限定：`vec.push(x, 1)` |
| 私有 | 不写进 `export`；名字加 `__` 前缀只是提醒 |
| 谓词 | 返回 0/1，名字用 `is_` 开头 |
| 类型标签字段 | `record[ kind: "token" ]` |
| 连字符 | 绝对不用，`-` 是减号 |

**不要写 `vec_push`。** 模块限定已经表达了归属，前缀是纯冗余。

## 7. 模块初始化只建绑定

模块的顶层语句在首次被 `import` 时执行一次。所以：

```nblang
;; 可以
let io = import("std/core/io");
let empty = [];
let keywords = ["let", "var", "if"];

;; 不要
let f = io.open("config", 0, 0);   ;; IO 放函数里
for let x in big_list { heavy(x) }  ;; 长循环放函数里
```

副作用放进函数，由 `main` 按需要的顺序调。理由：初始化顺序由依赖图决定，你在初始化里做实事，就等于把程序流程交给依赖图去排，而依赖图是为了编译期检查才存在的。

## 8. std / lib / vendor

| 目录 | 是什么 | 谁维护 |
|---|---|---|
| `std/` | 语言标准库，实现 `02` §3.1 规定的接口 | 跟语言一起走 |
| `lib/` | 本项目的模块 | 你 |
| `vendor/` | 第三方 `.mud`，通过 `-I vendor` 引入 | 别人 |

`std/` 里只有编译器项目需要放；普通项目用安装好的 `std`，靠 `-I` 指过去。

## 9. 测试

`test/` 下每个文件都是**独立可执行程序**，各自 `export main`。

```nblang
;; test/vec_test.mud
let vec = import("std/core/vec");
let io  = import("std/core/io");
let string = import("std/core/string");
let say = io.say;

let expect = lmb (let got, let want, let what) {
  if got != want { io.panic(string.format("{}: want {} got {}", [what, want, got])) }
};

let main = lmb () {
  let v = vec.new();
  vec.push(v, 1);
  expect(vec.len(v), 1, "push length");
  say("ok")
};

export main;
```

```sh
# test/run.sh
set -e
for f in test/*_test.mud; do
  ../build/nblc "$f" -I ../lib -o /tmp/t && /tmp/t || { echo "FAIL $f"; exit 1; }
done
echo ok
```

约定：**通过退 0，失败走 `panic`（退 2）**。文件名以 `_test.mud` 结尾是 runner 的发现规则。

## 10. Makefile

```make
NBLANG ?= /usr/local/nblang
SRC    := main.mud lib/lexer.mud lib/ast.mud lib/parse/expr.mud lib/parse/stmt.mud
NBLF   := -I lib -I $(NBLANG)

prog: $(SRC)
	nblc main.mud $(NBLF) -o $@

test: prog
	sh test/run.sh

clean:
	rm -f prog
```

`SRC` 列的是**依赖**，只为了让 `make` 知道什么时候重编。编译器不做增量，它太快了，不值得做。

## 11. 编译器自身

```
src/
  main.mud        装配：命令行、按 flag 分发、导出 main
  lexer.mud       依赖：无
  modules.mud     模块名解析与顶层扫描；依赖：lexer
  ast.mud         依赖：无
  parser.mud      依赖：lexer, modules, ast
  emit_c.mud      依赖：ast
  lib/            ← 不，编译器的库也该在 src/ 下平铺，除非超过 15 个文件
```

编译器项目要额外注意两点：

1. **必须 `export main` 的只有一个**：`main.mud`。
2. **`std/` 由它自己提供**，而且 `02` §3.1 那张表是它的验收清单——缺一个名字就不算实现完。