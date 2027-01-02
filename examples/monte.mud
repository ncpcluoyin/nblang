;;一个简单的蒙特卡洛采样示例

let time = import("std/c/time");
let io = import("std/core/io");
let say = io.say;
let string = import("std/core/string");
let type = import("std/core/type");
let to_float = type.to_float;

export main;

let f = lmb(let x){x * x * x};

;; 跨平台 MINSTD 伪随机数步进（避免 Windows 下 C rand() 的 RAND_MAX 仅 32767）。
;; 2147483646 * 48271 ≈ 1.04e14，在 i64 范围内安全无溢出。
let rng_mod = 2147483647;
let rng_next = lmb(let s<int>)<int> {
    (s * 48271) % rng_mod
};

let main = lmb(){
    var i = 0;
    var inner = 0;
    var outer = 0;
    let upper = 100;
    let downer = 0;
    let left = 0;
    let right = 4;

    ;; initialize the random number generator
    var state = time.time(null<handle>) % rng_mod;
    if state <= 0 { state = 123456789 };
    let inv_mod = 1.0 / to_float(rng_mod);

    while i < 1000000 {
        state = rng_next(state);
        let x = to_float(state) * inv_mod * (right - left) + left;
        state = rng_next(state);
        let y = to_float(state) * inv_mod * (upper - downer) + downer;
        if f(x) > y {
            inner = inner + 1;
        }else{
            outer = outer + 1;
        };
        i = i + 1;
    };
    let ratio = to_float(inner) / to_float(inner + outer);
    let result = ratio * (upper - downer) * (right - left);
    say(string.format("ratio:{},result:{}",[ratio,result]));
};