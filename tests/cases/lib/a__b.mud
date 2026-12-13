;; 测试模块：模块名 "a/b" 与 "a__b" 经 <mangled> 后必须不同（09 §3）。
let v = "underscore";

export v;