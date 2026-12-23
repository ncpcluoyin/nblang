;; v4.mud — v4 静态新语法示意：类型标注、Option/vec/map/record/fn、类型转换。
let io = import("std/core/io");
let option = import("std/core/option");
let map = import("std/core/map");

type Numeric = <int, float>;
enum MaybeInt { Some = 1 { value: int }, None = 0 { } }

let add = lmb<T:Numeric>(let a<T>, let b<T>)<T> { a + b };
let apply = lmb<T>(let f<fn(T) -> T>, let x<T>)<T> { f(x) };
let add_int = lmb (let a<int>, let b<int>)<int> { a + b };
let identity = lmb (let x<str>)<str> { x };
let make_pair = lmb (let n<int>)<record[n:int, name:str]> {
  record[n: n, name: "pair"]
};

let main = lmb ()<int> {
  let x<int> = add(1, 2);
  let y<float> = add(1.5, 2.5);
  defer io.say("done");
  let s<str> = identity("v4");
  let maybe<str?> = null;
  let v<vec<int>> = [1, 2, 3];
  let m<map<str, int>> = map.new();
  let o<Option<int>> = option.some(x);
  let r<record[n:int, name:str]> = make_pair(x);
  let f<fn(int) -> int> = lmb (let z<int>)<int> { z + 1 };
  let g<int> = apply<int>(f, 4);
  let res<Result<int, str>> = ok(x);
  let casted<int> = 3.5<int>;
  let ok<int> = 1 < 2;
  match x {
    1 -> io.say("one"),
    _ -> io.say(s),
  };
  f(casted);
  0
};

export main;
