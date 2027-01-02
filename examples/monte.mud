;;一个简单的蒙特卡洛采样示例

let time = import("std/c/time");
let stdlib = import("std/c/stdlib");
let io = import("std/core/io");
let say = io.say;
let string = import("std/core/string");
let type = import("std/core/type");
let to_float = type.to_float;

export main;

let f = lmb(let x){x * x * x};

let main = lmb(){
    var i = 0;
    var inner = 0;
    var outer = 0;
    let upper = 100;
    let downer = 0;
    let left = 0;
    let right = 4;

    ;;initialize the random number generator
    stdlib.srand(time.time(null<handle>));

    while i < 1000000 {
        let x = (stdlib.rand() % ((right - left) * 100000)) / 1.0e5 + left;
        let y = (stdlib.rand() % ((upper - downer) * 100000)) / 1.0e5 + downer; 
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