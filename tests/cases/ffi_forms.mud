;; ffi_forms.mud — v3.20/3.21 的绑定形式：c_bind_alloc / c_bind_deref /
;; c_bind_deref_set / c_bind_field / c_bind_field_set，以及"绑定可以写在
;; 函数体里"（07 §1：c_bind_* 是普通表达式）。
let std = import("prelude");
let say = std.say;
let format = std.format;

c_header "stdint.h";
c_header "math.h";
c_header "string.h";
c_header "time.h";

let main = lmb () {
  ;; 函数体里绑：分配、写、读一个 int64_t
  let alloc_i64 = c_bind_alloc("int64_t");
  let get_i64 = c_bind_deref("int64_t", int);
  let set_i64 = c_bind_deref_set("int64_t", int);
  let h = alloc_i64();
  set_i64(h, 42);
  say(format("deref {}", [get_i64(h)]));

  ;; struct tm 的字段读写（偏移交给 cc）
  let alloc_tm = c_bind_alloc("struct tm");
  let get_year = c_bind_field("struct tm", "tm_year", int);
  let set_year = c_bind_field_set("struct tm", "tm_year", int);
  let tm = alloc_tm();
  set_year(tm, 126);
  say(format("field {}", [get_year(tm)]));

  ;; 函数值绑定也不限位置
  let sqrt = c_bind_func("sqrt", [float], float);
  say(format("sqrt {}", [sqrt(9.0)]));

  ;; cstr：只认 NUL 的 C 函数，只要指针、不带长度
  let strlen = c_bind_func("strlen", [cstr], int);
  say(format("strlen {}", [strlen("hello")]));

  say("ffi forms ok")
};

export main;
