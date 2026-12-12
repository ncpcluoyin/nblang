;; 编译错误用例的辅助模块：一个只导出 make/first 的普通模块。
let make = lmb (let a, let b) { record[ first: a, second: b ] };
let first = lmb (let p) { p.first };

export make, first;