;; 编译错误：rest 必须是最后一个参数。
c_link "nbrt";

let f = c_bind_func("nb_format", [rest, str], value);

let main = lmb () {
  0
};

export f, main;