;; CLI 快照用例：覆盖主要语法形状（只做 -tokens / -ast，不运行）。
let x = 1 + 2 * 3;
var y = [1, 2, 3];
let f = lmb (let a, var b) {
  if a < b { a } else { b }
};
let r = record[ name: "n", value: f(1, 2) ];
let s = "hi\n";
let esc = "A\x01\0";
while x < 10 { x = x + 1 }
for let v in y { v }
let m = match r.name { "n" -> 1, null -> 2, _ -> 3 };
let z = record[ a: 1 ].a;
