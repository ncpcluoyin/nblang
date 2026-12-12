;; 编译错误：参数角色是封闭集合。
c_link "nbrt";

let f = c_bind_func("nb_length", [integer], value);

let main = lmb () {
  0
};

export f, main;