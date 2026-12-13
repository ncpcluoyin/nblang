;; 编译错误：c_bind_alloc 的类型名不能带指针/方括号（原样拼进 C 的只有类型名）。
let bad = c_bind_alloc("struct tm *");

let main = lmb () { null };

export main;