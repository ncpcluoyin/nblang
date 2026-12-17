;; std/c/math.mud — C 数学库绑定（spec/10-std-c.md §2）
;;
;; 职责：把 libm 的 fp64 通道搬成 nblang 名字；语言 float <-> C double。
;; 依赖：外部 C 库 math.h / libm。
;; 对应规范：10 §2 的 math 一节；08 §8 绑定层不与头文件一一对应。
;;
;; 备注：c_link "m" 是 POSIX 的 libm。Windows 没有 -lm（符号在 CRT 里），
;; 构建脚本（build.py / tests/run.py）在 Windows 上会跳过这一项；绑定声明
;; 本身不受影响。

c_header "math.h";
c_link "m";

let sqrt  = c_bind_func("sqrt",  [float], float);
let pow   = c_bind_func("pow",   [float, float], float);
let floor = c_bind_func("floor", [float], float);
let ceil  = c_bind_func("ceil",  [float], float);
let fabs  = c_bind_func("fabs",  [float], float);

export sqrt, pow, floor, ceil, fabs;