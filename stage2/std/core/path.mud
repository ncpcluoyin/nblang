;; std/core/path.mud — 轻量路径工具（join / dirname / basename / ext / norm）

import [
  "std/core/array",
  "std/core/string",
  "std/core/vec",
];

let __is_sep = lmb (let b<int>)<int> {
  if b == 47 or b == 92 { 1 } else { 0 }
};

let __to_posix = lmb (let p<str>)<str> {
  let n = array.len(p);
  let out<vec<str>> = vec.new();
  var i = 0;
  while i < n {
    let b = string.byte_at(p, i);
    if b == 92 { vec.push(out, "/") }
    else { vec.push(out, string.slice(p, i, i + 1)) };
    i = i + 1
  };
  string.join(vec.to_array(out), "")
};

let norm = lmb (let p<str>)<str> {
  let s = __to_posix(p);
  let n = array.len(s);
  if n == 0 { return "." };
  var abs = 0;
  var start = 0;
  if string.byte_at(s, 0) == 47 { abs = 1; start = 1 };
  let parts<vec<str>> = vec.new();
  var i = start;
  var seg_start = start;
  while i <= n {
    var at_sep = 0;
    if i == n { at_sep = 1 }
    else if string.byte_at(s, i) == 47 { at_sep = 1 };
    if at_sep == 1 {
      let seg = string.slice(s, seg_start, i);
      if seg == "" or seg == "." {
        ;; skip
      } else if seg == ".." {
        if vec.len(parts) > 0 and vec.get(parts, vec.len(parts) - 1) != ".." {
          vec.pop(parts)
        } else if abs == 0 {
          vec.push(parts, "..")
        }
      } else {
        vec.push(parts, seg)
      };
      seg_start = i + 1
    };
    i = i + 1
  };
  let joined = string.join(vec.to_array(parts), "/");
  if abs == 1 {
    if joined == "" { return "/" };
    return string.format("/{}", [joined])
  };
  if joined == "" { return "." };
  joined
};

let join = lmb (let a<str>, let b<str>)<str> {
  if array.len(a) == 0 { return norm(b) };
  if array.len(b) == 0 { return norm(a) };
  let b0 = string.byte_at(b, 0);
  if __is_sep(b0) == 1 { return norm(b) };
  norm(string.format("{}/{}", [a, b]))
};

let basename = lmb (let p<str>)<str> {
  let s = __to_posix(p);
  var end = array.len(s);
  while end > 1 and string.byte_at(s, end - 1) == 47 { end = end - 1 };
  var i = end - 1;
  while i >= 0 {
    if string.byte_at(s, i) == 47 {
      return string.slice(s, i + 1, end)
    };
    i = i - 1
  };
  string.slice(s, 0, end)
};

let dirname = lmb (let p<str>)<str> {
  let s = __to_posix(p);
  var end = array.len(s);
  while end > 1 and string.byte_at(s, end - 1) == 47 { end = end - 1 };
  var i = end - 1;
  while i >= 0 {
    if string.byte_at(s, i) == 47 {
      if i == 0 { return "/" };
      return string.slice(s, 0, i)
    };
    i = i - 1
  };
  "."
};

let ext = lmb (let p<str>)<str> {
  let base = basename(p);
  let n = array.len(base);
  var i = n - 1;
  while i > 0 {
    if string.byte_at(base, i) == 46 {
      return string.slice(base, i, n)
    };
    i = i - 1
  };
  ""
};

export join, dirname, basename, ext, norm;
