;; std/core/cli.mud — 极简命令行参数解析（位置参数 / --flag / --key=val）

import [
  "std/core/array",
  "std/core/map",
  "std/core/option",
  "std/core/string",
  "std/core/vec",
];

let Args<type> = record[
  pos: vec<str>,
  flags: map<str, int>,
  opts: map<str, str>,
];

let parse = lmb (let argv<arr<str>>)<Args> {
  let pos<vec<str>> = vec.new();
  let flags<map<str, int>> = map.new();
  let opts<map<str, str>> = map.new();
  var i = 0;
  let n = array.len(argv);
  while i < n {
    let a = array.at(argv, i);
    let alen = array.len(a);
    if alen > 2 and string.byte_at(a, 0) == 45 and string.byte_at(a, 1) == 45 {
      let body = string.slice(a, 2, alen);
      let eq = string.find(body, "=", 0);
      if eq >= 0 {
        let k = string.slice(body, 0, eq);
        let v = string.slice(body, eq + 1, array.len(body));
        map.put(opts, k, v)
      } else {
        map.put(flags, body, 1)
      }
    } else {
      vec.push(pos, a)
    };
    i = i + 1
  };
  record[ pos: pos, flags: flags, opts: opts ]
};

let has_flag = lmb (let args<Args>, let name<str>)<int> {
  if map.has(args.flags, name) == 1 { 1 } else { 0 }
};

let get_opt = lmb (let args<Args>, let name<str>)<Option<str>> {
  if map.has(args.opts, name) == 1 {
    option.some(map.get(args.opts, name))
  } else {
    option.none()
  }
};

let get_opt_or = lmb (let args<Args>, let name<str>, let fallback<str>)<str> {
  if map.has(args.opts, name) == 1 {
    map.get(args.opts, name)
  } else {
    fallback
  }
};

let pos_count = lmb (let args<Args>)<int> {
  vec.len(args.pos)
};

let pos_at = lmb (let args<Args>, let idx<int>)<str> {
  vec.get(args.pos, idx)
};

export Args, parse, has_flag, get_opt, get_opt_or, pos_count, pos_at;
