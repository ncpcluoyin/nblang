;; mem_null.mud — 测试辅助：返回角色 handle（NULL 转成 null）。
c_header "stdlib.h";

let malloc = c_bind_func("malloc", [int], handle);

export malloc;