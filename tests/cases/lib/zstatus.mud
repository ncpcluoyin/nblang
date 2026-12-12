;; zstatus.mud — 测试辅助：返回角色 status（0 成功给 null，非 0 panic）。
;; 名字以 zlib 开头所在用例会走 SKIP 逻辑，这个模块本身不是用例。
c_header "zlib.h";
c_link "z";

let compress_status = c_bind_func("compress2", [out_bytes, str, int], status);

export compress_status;