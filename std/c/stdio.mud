;; std/c/stdio.mud — 只绑定常量（spec/10-std-c.md §2）
;;
;; 职责：把 stdio.h 的 SEEK_* 宏暴露成语言侧 int 值。
;; 依赖：外部 C 库 stdio.h。
;; 对应规范：10 §2 的 stdio 一节；c_bind_value "每次读、不是快照"（07 §4）。
;;
;; c_bind_value 生成的是一个零参 getter，每次取值都重新求值 C 符号，所以
;; 宏/全局变量都适用。文件句柄本身由 std/core/io 的 open / close 管。

c_header "stdio.h";

let seek_set = c_bind_value("SEEK_SET", int);
let seek_cur = c_bind_value("SEEK_CUR", int);
let seek_end = c_bind_value("SEEK_END", int);

export seek_set, seek_cur, seek_end;