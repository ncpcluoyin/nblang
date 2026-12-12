;; 编译错误：可达模块中两个模块导出 main。
let a = import("has_main_a");
let b = import("has_main_b");

let x = 1;

export x;