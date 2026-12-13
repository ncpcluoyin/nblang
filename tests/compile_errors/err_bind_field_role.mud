;; 编译错误：c_bind_field 的字段角色只能是 int/float/handle/str。
c_header "time.h";
let bad = c_bind_field("struct tm", "tm_year", value);

let main = lmb () { null };

export main;