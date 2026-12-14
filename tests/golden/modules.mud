;; modules.mud — 多模块语料的 codegen 形状：nb_mod_*、init 的静态名字表、
;; 跨模块字段访问（nb_field_c）与调用（nb_call）。期望产物在同目录 modules.c；
;; 重新生成见 shapes.mud 的文件头。
let pair = import("lib/pair");

;; 转手一次 record：锁住形参/局部/字段写的形状。
let describe = lmb (let p) {
  record[ first: p.first, second: p.second ]
};

let main = lmb () {
  let a = pair.make(1, 2);
  let b = pair.swap(a);
  record[ swapped: b, tag: pair.tag, original: describe(a) ]
};

export main, describe;
