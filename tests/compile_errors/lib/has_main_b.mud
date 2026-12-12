;; 编译错误用例的辅助模块：导出 main（用于制造 ambiguous entry）。
let main = lmb () { 2 };

export main;