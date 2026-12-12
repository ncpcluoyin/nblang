;; std/c/math.mud — C 数学库绑定（spec/07-ffi.md、guide §10）
;;
;; 职责：把 libm 的 fp64 通道搬成 nblang 名字；语言 float <-> C double。
;; 依赖：外部 C 库 math.h / libm。
;; 对应规范：02 §2 "std/c = 外部 C 库绑定"；08 §8 绑定层不与头文件一一对应。
;;
;; 备注：c_link "m" 是 POSIX 的 libm；Windows/MSVC 没有 -lm，构建脚本在
;; Windows 上需要跳过这个链接项（见任务报告里的跨平台说明）。函数符号
;; 本身在 CRT 里都有，绑定声明不受影响。

c_header "math.h";
c_link "m";

let sqrt  = c_bind_func("sqrt",  [float], float);
let pow   = c_bind_func("pow",   [float, float], float);
let floor = c_bind_func("floor", [float], float);
let ceil  = c_bind_func("ceil",  [float], float);
let fabs  = c_bind_func("fabs",  [float], float);

export sqrt, pow, floor, ceil, fabs;