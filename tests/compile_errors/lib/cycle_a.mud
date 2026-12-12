;; 循环依赖的一半：a -> b -> a。
let b = import("cycle_b");

let x = 1;

export x;