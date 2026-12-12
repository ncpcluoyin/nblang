;; 循环依赖的另一半：b -> a。
let a = import("cycle_a");

let y = 2;

export y;