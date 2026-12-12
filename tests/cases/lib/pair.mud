;; pair.mud — 测试用辅助模块（tests/cases/lib/），演示模块记录与跨模块调用。
let make = lmb (let a, let b) { record[ first: a, second: b ] };
let first = lmb (let p) { p.first };
let second = lmb (let p) { p.second };
let swap = lmb (let p) { record[ first: p.second, second: p.first ] };

export make, first, second, swap;