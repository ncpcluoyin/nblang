;; 编译错误：返回角色 bytes 必须有 out_bytes 参数。
c_link "nbrt";

let f = c_bind_func("nb_split", [str, str], bytes);

let main = lmb () {
  0
};

export f, main;