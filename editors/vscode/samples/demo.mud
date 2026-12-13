;; demo.mud — 普通模块：把 nblang v3.22 的常见词法形状摆在一起，用来看高亮。
;; 注释是 `;;` 到行尾；单个 `;` 是语句结束符，不是注释。
let io = import("std/core/io");
let string = import("std/core/string");
let say = io.say;
let format = string.format;

let answer = 42;              ;; 整数字面量
let mask = 0x1F;              ;; 十六进制
let ratio = 1.5e-3;           ;; 浮点（小数点后必须有数字）
let text = "escapes: \" \\ \n \t \0 \x41";
let nothing = null;

;; 函数：参数必须带 let / var（v3.7 起）
let add = lmb (let a, let b) {
  a + b
};

let bump = lmb (var x) {
  x = x + 1;
  x
};

;; 记录与字段访问
let point = record[ x: 1, y: 2 ];
point.x = point.x + 1;

;; 控制流与 match：模式只有字面量、null、_，可以带守卫
let describe = lmb (let v) {
  match v {
    0            -> "zero",
    "hi"         -> "greeting",
    null         -> "nothing",
    2.5          -> "two and a half",
    _ if v != v  -> "nan",
    _            -> "other",
  }
};

;; 运算符：符号与词化两种；is / in 只收引用类型与数组
let ok = 1 < 2 and not 0 or 3 in [1, 2, 3];
let same = point is not null;

;; FFI：c_header / c_link 是顶层语句；c_bind_* 是普通表达式（v3.21 起不限位置）
c_header "time.h";
let clock     = c_bind_func("clock", [], int);
let localtime = c_bind_func("localtime", [int_ptr], handle);
let now_time  = c_bind_func("time", [handle], int);
let tm_alloc  = c_bind_alloc("struct tm");
let tm_year   = c_bind_field("struct tm", "tm_year", int);
let set_year  = c_bind_field_set("struct tm", "tm_year", int);
let deref_i64 = c_bind_deref("int64_t", int);
let strlen    = c_bind_func("strlen", [cstr], int);
let strftime  = c_bind_func("strftime", [out_buf, cstr, handle], bytes);

;; v3.15 的 format 收数组：format(tpl, [args...])
let main = lmb () {
  say(format("{} {}", [answer, add(1, 2)]))
};

export answer, describe, ok, same, main;
