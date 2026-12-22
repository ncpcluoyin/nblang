;; std/core/sort.mud — 数组排序工具（泛型比较器）。
let array = import("std/core/array");
let string = import("std/core/string");

;; 返回新数组；cmp(a, b) < 0 表示 a 在 b 前，> 0 表示 a 在 b 后。
;; 稳定插入排序：不修改输入数组。
let sorted_by = lmb<T>(let xs<arr<T>>, let cmp<fn(T, T) -> int>)<arr<T>> {
  let out<arr<T>> = array.copy(xs);
  let n = array.len(out);
  var i = 1;
  while i < n {
    let v<T> = array.at(out, i);
    var j = i - 1;
    while j >= 0 {
      let prev<T> = array.at(out, j);
      if cmp(prev, v) <= 0 { break };
      array.set_at(out, j + 1, prev);
      j = j - 1
    };
    array.set_at(out, j + 1, v);
    i = i + 1
  };
  out
};

;; int 数组升序。
let ints = lmb (let xs<arr<int>>)<arr<int>> {
  sorted_by<int>(xs, lmb (let a<int>, let b<int>)<int> {
    if a < b { -1 } else { if a > b { 1 } else { 0 } }
  })
};

;; str 数组升序（字节字典序）。
let strs = lmb (let xs<arr<str>>)<arr<str>> {
  sorted_by<str>(xs, lmb (let a<str>, let b<str>)<int> {
    string.compare(a, b)
  })
};

;; float 数组升序。
let floats = lmb (let xs<arr<float>>)<arr<float>> {
  sorted_by<float>(xs, lmb (let a<float>, let b<float>)<int> {
    if a < b { -1 } else { if a > b { 1 } else { 0 } }
  })
};

export sorted_by, ints, strs, floats;
