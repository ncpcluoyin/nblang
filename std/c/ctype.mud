;; std/c/ctype.mud — C 字符分类库绑定
;;
;; 职责：把 ctype.h 的谓词/转换搬成 nblang 名字。
;; 依赖：外部 C 库 ctype.h（libc）。
;; 对应规范：02 §2 "std/c = 外部 C 库绑定"；08 §8 绑定层不与头文件一一对应。
;;
;; 注意：C 标准只保证谓词返回 0 / 非 0，不保证恰好是 1；需要 0/1 时在
;; 调用侧用 `(not (= x 0))` 归一，别把它直接当算术量。转换函数
;; (toupper/tolower) 返回 int，参数必须在 EOF 或 unsigned char 范围内。

c_header "ctype.h";

let isalpha = c_bind_func("isalpha", [int], int);
let isdigit = c_bind_func("isdigit", [int], int);
let isalnum = c_bind_func("isalnum", [int], int);
let isspace = c_bind_func("isspace", [int], int);
let isupper = c_bind_func("isupper", [int], int);
let islower = c_bind_func("islower", [int], int);
let toupper = c_bind_func("toupper", [int], int);
let tolower = c_bind_func("tolower", [int], int);

export isalpha, isdigit, isalnum, isspace, isupper, islower, toupper, tolower;