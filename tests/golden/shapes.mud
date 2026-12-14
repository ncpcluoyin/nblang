;; shapes.mud — codegen 形状快照的语料（同目录 shapes.c 是它的整份 C 产物）。
;;
;; 目的不是"跑出什么结果"（那由 tests/cases 负责），而是**把生成的 C 的形状
;; 钉住**：静态名字表、栈/arena 作用域的选法、字符串字面量、字段下标缓存、
;; FFI glue、控制流骨架、顶层布局……任何 emit_c / lower 的排版或决策变化都会
;; 在 golden 里显形。所以这里**不** import 大 std 模块（io/string/vec/map），
;; 否则 diff 会被 std 的产物淹没；只留最小组件，覆盖率不降。
;;
;; 重新生成（改动产物形状之后，diff 要能一眼看明白）：
;;     python tests/run.py --update -k shapes
;; 用某个具体编译器生成：
;;     python tests/run.py --nblc build/old/nblc --update -k shapes
let array = import("std/core/array");
let len = array.len;
let at = array.at;

c_header "math.h";
let sqrt = c_bind_func("sqrt", [float], float);

;; 顶层字面量与常量：模块记录的静态值 + init 的静态名字表。
let greeting = "hello";
let table = [1, 2, 3];

;; 逃逸的闭包：函数体里有 lmb ⇒ 它的作用域只能进 arena。
let make_adder = lmb (let n) {
  lmb (let x) { x + n }
};

;; 不逃逸的函数：函数体与块都可以放栈上。
let sum_to = lmb (let n) {
  var acc = 0;
  var i = 0;
  while i < n {
    acc = acc + i;
    i = i + 1
  };
  acc
};

let main = lmb () {
  ;; 无绑定的块：不建作用域（09 §2.0 规则 1）。
  let plain = { 1 + 2 };

  ;; 有绑定的块：栈作用域 + 静态名字表。
  let scoped = {
    let a = 10;
    var b = 20;
    b = b + a;
    b
  };

  ;; 字符串字面量是 static NbStr；字段读是 nb_field_c（每调用点缓存）。
  let rec = record[ name: "nblang", value: 7 ];
  rec.value = rec.value + 1;

  ;; for + match + 数组字面量 / 索引 / len。
  var seen = 0;
  for let x in table {
    seen = seen + match x { 2 -> 2, _ -> 1, }
  };
  let total = len(table) + at(table, 0);

  let add5 = make_adder(5);
  record[ a: plain, b: scoped, c: rec, d: seen, e: total,
          f: add5(1), g: sum_to(4), h: sqrt(9.0), i: greeting ]
};

export main, greeting, sum_to;
