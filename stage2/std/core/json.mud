;; std/core/json.mud — 最小可用 JSON 序列化与解析（null / bool / int / float / str / arr / obj）

import [
  "std/core/array",
  "std/core/option",
  "std/core/result",
  "std/core/string",
  "std/core/vec",
];

let J_NULL  = 0;
let J_BOOL  = 1;
let J_INT   = 2;
let J_FLOAT = 3;
let J_STR   = 4;
let J_ARR   = 5;
let J_OBJ   = 6;

let Json<type> = record[
  k: int,
  bval: int,
  ival: int,
  fval: float,
  sval: str,
  items: arr<Json>,
  keys: arr<str>,
  vals: arr<Json>,
];

let jnull = lmb ()<Json> {
  record[ k: J_NULL, bval: 0, ival: 0, fval: 0.0, sval: "", items: [], keys: [], vals: [] ]
};

let jbool = lmb (let v<int>)<Json> {
  var b = 0;
  if v != 0 { b = 1 };
  record[ k: J_BOOL, bval: b, ival: 0, fval: 0.0, sval: "", items: [], keys: [], vals: [] ]
};

let jint = lmb (let v<int>)<Json> {
  record[ k: J_INT, bval: 0, ival: v, fval: 0.0, sval: "", items: [], keys: [], vals: [] ]
};

let jfloat = lmb (let v<float>)<Json> {
  record[ k: J_FLOAT, bval: 0, ival: 0, fval: v, sval: "", items: [], keys: [], vals: [] ]
};

let jstr = lmb (let v<str>)<Json> {
  record[ k: J_STR, bval: 0, ival: 0, fval: 0.0, sval: v, items: [], keys: [], vals: [] ]
};

let jarr = lmb (let items<arr<Json>>)<Json> {
  record[ k: J_ARR, bval: 0, ival: 0, fval: 0.0, sval: "", items: items, keys: [], vals: [] ]
};

let jobj = lmb (let keys<arr<str>>, let vals<arr<Json>>)<Json> {
  record[ k: J_OBJ, bval: 0, ival: 0, fval: 0.0, sval: "", items: [], keys: keys, vals: vals ]
};

let escape_str = lmb (let s<str>)<str> {
  let out<vec<str>> = vec.new();
  vec.push(out, "\"");
  let n = array.len(s);
  var i = 0;
  while i < n {
    let b = string.byte_at(s, i);
    if b == 34 { vec.push(out, "\\\"") }
    else if b == 92 { vec.push(out, "\\\\") }
    else if b == 10 { vec.push(out, "\\n") }
    else if b == 13 { vec.push(out, "\\r") }
    else if b == 9 { vec.push(out, "\\t") }
    else { vec.push(out, string.slice(s, i, i + 1)) };
    i = i + 1
  };
  vec.push(out, "\"");
  string.join(vec.to_array(out), "")
};

let stringify = lmb (let v<Json>)<str> {
  if v.k == J_NULL { return "null" };
  if v.k == J_BOOL {
    if v.bval != 0 { return "true" } else { return "false" }
  };
  if v.k == J_INT { return string.to_string(v.ival) };
  if v.k == J_FLOAT { return string.to_string(v.fval) };
  if v.k == J_STR { return escape_str(v.sval) };
  if v.k == J_ARR {
    let parts<vec<str>> = vec.new();
    var i = 0;
    while i < array.len(v.items) {
      vec.push(parts, stringify(array.at(v.items, i)));
      i = i + 1
    };
    return string.format("[{}]", [string.join(vec.to_array(parts), ",")])
  };
  let parts<vec<str>> = vec.new();
  var i = 0;
  let kn = array.len(v.keys);
  let vn = array.len(v.vals);
  while i < kn and i < vn {
    let pair = string.format("{}:{}", [escape_str(array.at(v.keys, i)), stringify(array.at(v.vals, i))]);
    vec.push(parts, pair);
    i = i + 1
  };
  string.format("{{{}}}", [string.join(vec.to_array(parts), ",")])
};

let Parser<type> = record[
  s: str,
  pos: int,
  n: int,
  err: str,
];

let __skip_ws = lmb (let p<Parser>)<null> {
  while p.pos < p.n {
    let b = string.byte_at(p.s, p.pos);
    if b == 32 or b == 9 or b == 10 or b == 13 { p.pos = p.pos + 1 }
    else { return null }
  };
  null
};

let __parse_str = lmb (let p<Parser>)<str> {
  if p.pos >= p.n or string.byte_at(p.s, p.pos) != 34 {
    p.err = "expected '\"'";
    return ""
  };
  p.pos = p.pos + 1;
  let out<vec<str>> = vec.new();
  while p.pos < p.n {
    let b = string.byte_at(p.s, p.pos);
    if b == 34 {
      p.pos = p.pos + 1;
      return string.join(vec.to_array(out), "")
    };
    if b == 92 {
      p.pos = p.pos + 1;
      if p.pos >= p.n { p.err = "unterminated escape"; return "" };
      let e = string.byte_at(p.s, p.pos);
      if e == 34 { vec.push(out, "\"") }
      else if e == 92 { vec.push(out, "\\") }
      else if e == 110 { vec.push(out, "\n") }
      else if e == 114 { vec.push(out, "\x0d") }
      else if e == 116 { vec.push(out, "\t") }
      else if e == 47 { vec.push(out, "/") }
      else { vec.push(out, string.slice(p.s, p.pos, p.pos + 1)) };
      p.pos = p.pos + 1
    } else {
      vec.push(out, string.slice(p.s, p.pos, p.pos + 1));
      p.pos = p.pos + 1
    }
  };
  p.err = "unterminated string";
  ""
};

let __parse_num = lmb (let p<Parser>)<Json> {
  let start = p.pos;
  var is_flt = 0;
  if p.pos < p.n and string.byte_at(p.s, p.pos) == 45 { p.pos = p.pos + 1 };
  while p.pos < p.n {
    let b = string.byte_at(p.s, p.pos);
    if b >= 48 and b <= 57 { p.pos = p.pos + 1 }
    else if b == 46 or b == 101 or b == 69 {
      is_flt = 1;
      p.pos = p.pos + 1;
      if p.pos < p.n and (string.byte_at(p.s, p.pos) == 43 or string.byte_at(p.s, p.pos) == 45) {
        p.pos = p.pos + 1
      }
    } else {
      break
    }
  };
  let tok = string.slice(p.s, start, p.pos);
  if array.len(tok) == 0 or tok == "-" {
    p.err = "invalid number";
    return jnull()
  };
  if is_flt == 1 {
    let fv<float> = string.parse_float(tok);
    return jfloat(fv)
  };
  let iv<int> = string.parse_int(tok);
  jint(iv)
};

let __parse_val = lmb (let p<Parser>)<Json> {
  __skip_ws(p);
  if p.pos >= p.n { p.err = "unexpected EOF"; return jnull() };
  let b = string.byte_at(p.s, p.pos);
  if b == 34 {
    return jstr(__parse_str(p))
  };
  if b == 110 and string.slice(p.s, p.pos, p.pos + 4) == "null" {
    p.pos = p.pos + 4;
    return jnull()
  };
  if b == 116 and string.slice(p.s, p.pos, p.pos + 4) == "true" {
    p.pos = p.pos + 4;
    return jbool(1)
  };
  if b == 102 and string.slice(p.s, p.pos, p.pos + 5) == "false" {
    p.pos = p.pos + 5;
    return jbool(0)
  };
  if b == 91 {
    p.pos = p.pos + 1;
    let items<vec<Json>> = vec.new();
    __skip_ws(p);
    if p.pos < p.n and string.byte_at(p.s, p.pos) == 93 {
      p.pos = p.pos + 1;
      return jarr(vec.to_array(items))
    };
    var done = 0;
    while done == 0 and p.err == "" {
      vec.push(items, __parse_val(p));
      __skip_ws(p);
      if p.pos < p.n and string.byte_at(p.s, p.pos) == 44 {
        p.pos = p.pos + 1
      } else if p.pos < p.n and string.byte_at(p.s, p.pos) == 93 {
        p.pos = p.pos + 1;
        done = 1
      } else {
        p.err = "expected ',' or ']'";
        done = 1
      }
    };
    return jarr(vec.to_array(items))
  };
  if b == 123 {
    p.pos = p.pos + 1;
    let keys<vec<str>> = vec.new();
    let vals<vec<Json>> = vec.new();
    __skip_ws(p);
    if p.pos < p.n and string.byte_at(p.s, p.pos) == 125 {
      p.pos = p.pos + 1;
      return jobj(vec.to_array(keys), vec.to_array(vals))
    };
    var done = 0;
    while done == 0 and p.err == "" {
      __skip_ws(p);
      let k = __parse_str(p);
      if p.err != "" { return jnull() };
      __skip_ws(p);
      if p.pos >= p.n or string.byte_at(p.s, p.pos) != 58 {
        p.err = "expected ':'";
        return jnull()
      };
      p.pos = p.pos + 1;
      let v = __parse_val(p);
      vec.push(keys, k);
      vec.push(vals, v);
      __skip_ws(p);
      if p.pos < p.n and string.byte_at(p.s, p.pos) == 44 {
        p.pos = p.pos + 1
      } else if p.pos < p.n and string.byte_at(p.s, p.pos) == 125 {
        p.pos = p.pos + 1;
        done = 1
      } else {
        p.err = "expected ',' or '}'";
        done = 1
      }
    };
    return jobj(vec.to_array(keys), vec.to_array(vals))
  };
  if b == 45 or (b >= 48 and b <= 57) {
    return __parse_num(p)
  };
  p.err = "unexpected character";
  jnull()
};

let parse = lmb (let s<str>)<Result<Json, str>> {
  let p<Parser> = record[ s: s, pos: 0, n: array.len(s), err: "" ];
  let v = __parse_val(p);
  if p.err != "" { return result.err<Json, str>(p.err) };
  __skip_ws(p);
  if p.pos != p.n { return result.err<Json, str>("trailing characters") };
  result.ok<Json, str>(v)
};

let obj_get = lmb (let v<Json>, let key<str>)<Option<Json>> {
  if v.k != J_OBJ { return option.none() };
  var i = 0;
  let kn = array.len(v.keys);
  while i < kn {
    if array.at(v.keys, i) == key { return option.some(array.at(v.vals, i)) };
    i = i + 1
  };
  option.none()
};

export J_NULL, J_BOOL, J_INT, J_FLOAT, J_STR, J_ARR, J_OBJ,
       Json, jnull, jbool, jint, jfloat, jstr, jarr, jobj,
       escape_str, stringify, parse, obj_get;
