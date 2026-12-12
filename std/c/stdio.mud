;; std/c/stdio.mud — 只绑定常量的例子（c_bind_value）
;;
;; 职责：把 stdio.h 的 SEEK_* 宏暴露成语言侧 int 值。
;; 依赖：外部 C 库 stdio.h。
;; 对应规范：07 §3 c_bind_value "是每次读、不是快照"；guide §10 的常量示例。
;;
;; c_bind_value 生成的是一个零参 getter，每次取值都重新求值 C 符号，所以
;; 宏/全局变量都适用。

c_header "stdio.h";

let seek_set = c_bind_value("SEEK_SET", int);
let seek_cur = c_bind_value("SEEK_CUR", int);
let seek_end = c_bind_value("SEEK_END", int);

export seek_set, seek_cur, seek_end;