;; pair.mud — golden 语料的辅助模块：模块记录（exports 顺序）与跨模块调用。
let make = lmb (let a, let b) {
  record[ first: a, second: b ]
};

let swap = lmb (let p) {
  record[ first: p.second, second: p.first ]
};

let tag = "pair";

export make, swap, tag;
