;; std/core/sort.mud — 数组排序工具（泛型比较器）。
let array = import("std/core/array");
let string = import("std/core/string");
let vec = import("std/core/vec");

;; 返回新数组；cmp(a, b) < 0 表示 a 在 b 前，> 0 表示 a 在 b 后。
;; 稳定自底向上归并排序：不修改输入数组。
let sorted_by = lmb<T>(let xs<arr<T>>, let cmp<fn(T, T) -> int>)<arr<T>> {
  let n = array.len(xs);
  var out<arr<T>> = array.copy(xs);
  if n <= 1 { return out };
  var tmp<arr<T>> = array.copy(xs);
  var width = 1;
  while width < n {
    var left = 0;
    while left < n {
      let mid = if left + width < n { left + width } else { n };
      let right = if mid + width < n { mid + width } else { n };
      var i = left;
      var j = mid;
      var k = left;
      while i < mid and j < right {
        if cmp(array.at(out, i), array.at(out, j)) <= 0 {
          array.set_at(tmp, k, array.at(out, i));
          i = i + 1
        } else {
          array.set_at(tmp, k, array.at(out, j));
          j = j + 1
        };
        k = k + 1
      };
      while i < mid {
        array.set_at(tmp, k, array.at(out, i));
        i = i + 1;
        k = k + 1
      };
      while j < right {
        array.set_at(tmp, k, array.at(out, j));
        j = j + 1;
        k = k + 1
      };
      left = right
    };
    let swap<arr<T>> = out;
    out = tmp;
    tmp = swap;
    width = width * 2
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

let sorted_vec = lmb<T>(let v<vec<T>>, let cmp<fn(T, T) -> int>)<vec<T>> {
  let xs = vec.to_array(v);
  let ys = sorted_by<T>(xs, cmp);
  vec.from_arr(ys)
};

export sorted_by, ints, strs, floats, sorted_vec;
