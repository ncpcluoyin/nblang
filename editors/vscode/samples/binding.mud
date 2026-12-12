;; binding.mud — 绑定模块：FFI 四个关键字与角色表的高亮示意。
;; 这是一个合法的绑定模块：顶层只有 c_header / c_link 与 c_bind_* 声明。
c_header "math.h";
c_link "m";

let sqrt     = c_bind_func("sqrt", [float], float);
let pow      = c_bind_func("pow", [float, float], float);
let compress = c_bind_func("compress2", [out_bytes, str, int], bytes);
let malloc   = c_bind_func("malloc", [int], handle!);
let write_fd = c_bind_func("write", [int, str], status);
let seek_set = c_bind_value("SEEK_SET", int);

export sqrt, pow, compress, malloc, write_fd, seek_set;