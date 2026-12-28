;; v4.mud — v4 静态新语法示意：类型标注、Option/vec/map/record/fn、trait、flow、类型转换。
import io: "std/core/io";
import [
  "std/core/option",
  "std/core/map",
  "std/core/vec",
  "std/core/result",
  src: "std/core/source",
  wf: "std/core/flow",
];

let Numeric<type> = <int, float>;
let Point<type> = record[x: int, y: int];
let Show = trait[ show: fn(Self) -> str ];
let Show<Point> = impl[
  show: lmb (self<Point>)<str> { "point" },
];
enum MaybeInt { Some = 1 { value: int }, None = 0 { } }

let add = lmb<T:Numeric>(let a<T>, let b<T>)<T> { a + b };
let apply = lmb<T>(let f<fn(T) -> T>, let x<T>)<T> { f(x) };
let add_int = lmb (let a<int>, let b<int>)<int> { a + b };
let identity = lmb (let x<str>)<str> { x };
let make_pair = lmb (let n<int>)<record[n:int, name:str]> {
  record[n: n, name: "pair"]
};
let inc = lmb (x<int>)<int> { x + 1 };

let main = lmb ()<int> {
  let x<int> = add(1, 2);
  let y<float> = add(1.5, 2.5);
  defer io.say("done");
  let s<str> = identity("v4");
  let maybe<str?> = null;
  let v<vec<int>> = vec.from_arr([1, 2, 3]);
  let m<map<str, int>> = map.new();
  let o<Option<int>> = option.some(x);
  let r<record[n:int, name:str]> = make_pair(x);
  let f<fn(int) -> int> = lmb (let z<int>)<int> { z + 1 };
  let g<int> = apply<int>(f, 4);
  let res<Result<int, str>> = result.ok<int, str>(x);
  let casted<int> = 3.5<int>;
  let ok<int> = 1 < 2;
  let xs<vec<int>> = src.range(0, 5) |> src.collect_int;
  let pipeline = flow<int>[ inc, lmb (n) { n * 2 }, ];
  let piped<int> = 3 |> add_int(10, -) |> pipeline;
  io.stdout <| "stream ok\n";
  "pipe write\n" |> io.stdout.write;
  match x {
    1 -> io.say("one"),
    _ -> io.say(s),
  };
  f(casted);
  0
};

export main;
