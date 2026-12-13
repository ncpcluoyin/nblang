;; 编译错误：out_bytes 与 out_buf 不能同时出现（容量走指针还是走值只能二选一）。
let f = c_bind_func("x", [out_bytes, out_buf], bytes);

let main = lmb () { null };

export main;