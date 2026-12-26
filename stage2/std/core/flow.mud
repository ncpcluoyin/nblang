;; std/core/flow.mud — 运行时可拼装方法链 / Workflow（v4）
;;
;; 支持运行时动态增删步骤、条件拼装、子链复合、观测钩子与 Result 短路传播。
let vec = import("std/core/vec");
let array = import("std/core/array");
let result = import("std/core/result");

let new = lmb<Ctx, E>()<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  let ns<vec<str>> = vec.new();
  let ss<vec<fn(Ctx) -> Result<Ctx, E>>> = vec.new();
  let hs<vec<fn(str, Ctx) -> null>> = vec.new();
  let call_fn = lmb (let init<Ctx>)<Result<Ctx, E>> {
    var cur<Ctx> = init;
    let n = vec.len(ss);
    let nh = vec.len(hs);
    var i = 0;
    while i < n {
      let sname = vec.get(ns, i);
      var hi = 0;
      while hi < nh {
        let hk = vec.get(hs, hi);
        hk(sname, cur);
        hi = hi + 1
      };
      let f = vec.get(ss, i);
      let r = f(cur);
      if result.is_err(r) == 1 {
        return r
      };
      cur = result.unwrap(r);
      i = i + 1
    };
    result.ok<Ctx, E>(cur)
  };
  record[ names: ns, steps: ss, hooks: hs, __call: call_fn ]
};

let step = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let name<str>, let f<fn(Ctx) -> Result<Ctx, E>>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  vec.push(wf.names, name);
  vec.push(wf.steps, f);
  wf
};

let step_if = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let cond<int>, let name<str>, let f<fn(Ctx) -> Result<Ctx, E>>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  if cond != 0 {
    vec.push(wf.names, name);
    vec.push(wf.steps, f)
  };
  wf
};

let on_step = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let hook<fn(str, Ctx) -> null>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  vec.push(wf.hooks, hook);
  wf
};

let compose = lmb<Ctx, E>(let a<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let b<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  let out = new<Ctx, E>();
  var i = 0;
  let na = vec.len(a.steps);
  while i < na {
    vec.push(out.names, vec.get(a.names, i));
    vec.push(out.steps, vec.get(a.steps, i));
    i = i + 1
  };
  var j = 0;
  let nb = vec.len(b.steps);
  while j < nb {
    vec.push(out.names, vec.get(b.names, j));
    vec.push(out.steps, vec.get(b.steps, j));
    j = j + 1
  };
  var k = 0;
  let ha = vec.len(a.hooks);
  while k < ha {
    vec.push(out.hooks, vec.get(a.hooks, k));
    k = k + 1
  };
  var m = 0;
  let hb = vec.len(b.hooks);
  while m < hb {
    vec.push(out.hooks, vec.get(b.hooks, m));
    m = m + 1
  };
  out
};

let names = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>)<arr<str>> {
  vec.to_array(wf.names)
};

let len = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>)<int> {
  vec.len(wf.steps)
};

let run = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let init<Ctx>)<Result<Ctx, E>> {
  let f = wf.__call;
  f(init)
};

let run_trace = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let init<Ctx>)<record[res:Result<Ctx, E>, ran:arr<str>, failed_at:str]> {
  var cur<Ctx> = init;
  let ran<vec<str>> = vec.new();
  let n = vec.len(wf.steps);
  let nh = vec.len(wf.hooks);
  var i = 0;
  while i < n {
    let sname = vec.get(wf.names, i);
    vec.push(ran, sname);
    var hi = 0;
    while hi < nh {
      let hk = vec.get(wf.hooks, hi);
      hk(sname, cur);
      hi = hi + 1
    };
    let f = vec.get(wf.steps, i);
    let r = f(cur);
    if result.is_err(r) == 1 {
      return record[ res: r, ran: vec.to_array(ran), failed_at: sname ]
    };
    cur = result.unwrap(r);
    i = i + 1
  };
  record[ res: result.ok<Ctx, E>(cur), ran: vec.to_array(ran), failed_at: "" ]
};

let map_step = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let name<str>, let f<fn(Ctx) -> Ctx>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  let wrapped = lmb (let x<Ctx>)<Result<Ctx, E>> { result.ok<Ctx, E>(f(x)) };
  step<Ctx, E>(wf, name, wrapped)
};

let map_step_if = lmb<Ctx, E>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]>, let cond<int>, let name<str>, let f<fn(Ctx) -> Ctx>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Result<Ctx, E>>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Result<Ctx, E>]> {
  if cond != 0 {
    let wrapped = lmb (let x<Ctx>)<Result<Ctx, E>> { result.ok<Ctx, E>(f(x)) };
    step<Ctx, E>(wf, name, wrapped)
  };
  wf
};

let pure_new = lmb<Ctx>()<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]> {
  let ns<vec<str>> = vec.new();
  let ss<vec<fn(Ctx) -> Ctx>> = vec.new();
  let hs<vec<fn(str, Ctx) -> null>> = vec.new();
  let call_fn = lmb (let init<Ctx>)<Ctx> {
    var cur<Ctx> = init;
    let n = vec.len(ss);
    let nh = vec.len(hs);
    var i = 0;
    while i < n {
      let sname = vec.get(ns, i);
      var hi = 0;
      while hi < nh {
        let hk = vec.get(hs, hi);
        hk(sname, cur);
        hi = hi + 1
      };
      let f = vec.get(ss, i);
      cur = f(cur);
      i = i + 1
    };
    cur
  };
  record[ names: ns, steps: ss, hooks: hs, __call: call_fn ]
};

let pure_step = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>, let name<str>, let f<fn(Ctx) -> Ctx>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]> {
  vec.push(wf.names, name);
  vec.push(wf.steps, f);
  wf
};

let pure_step_if = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>, let cond<int>, let name<str>, let f<fn(Ctx) -> Ctx>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]> {
  if cond != 0 {
    vec.push(wf.names, name);
    vec.push(wf.steps, f)
  };
  wf
};

let pure_on_step = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>, let hook<fn(str, Ctx) -> null>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]> {
  vec.push(wf.hooks, hook);
  wf
};

let pure_compose = lmb<Ctx>(let a<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>, let b<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>)<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]> {
  let out = pure_new<Ctx>();
  var i = 0;
  let na = vec.len(a.steps);
  while i < na {
    vec.push(out.names, vec.get(a.names, i));
    vec.push(out.steps, vec.get(a.steps, i));
    i = i + 1
  };
  var j = 0;
  let nb = vec.len(b.steps);
  while j < nb {
    vec.push(out.names, vec.get(b.names, j));
    vec.push(out.steps, vec.get(b.steps, j));
    j = j + 1
  };
  var k = 0;
  let ha = vec.len(a.hooks);
  while k < ha {
    vec.push(out.hooks, vec.get(a.hooks, k));
    k = k + 1
  };
  var m = 0;
  let hb = vec.len(b.hooks);
  while m < hb {
    vec.push(out.hooks, vec.get(b.hooks, m));
    m = m + 1
  };
  out
};

let pure_run = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>, let init<Ctx>)<Ctx> {
  let f = wf.__call;
  f(init)
};

let pure_names = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>)<arr<str>> {
  vec.to_array(wf.names)
};

let pure_len = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>)<int> {
  vec.len(wf.steps)
};

let pure_run_trace = lmb<Ctx>(let wf<record[names:vec<str>, steps:vec<fn(Ctx) -> Ctx>, hooks:vec<fn(str, Ctx) -> null>, __call:fn(Ctx) -> Ctx]>, let init<Ctx>)<record[res:Ctx, ran:arr<str>]> {
  var cur<Ctx> = init;
  let ran<vec<str>> = vec.new();
  let n = vec.len(wf.steps);
  let nh = vec.len(wf.hooks);
  var i = 0;
  while i < n {
    let sname = vec.get(wf.names, i);
    vec.push(ran, sname);
    var hi = 0;
    while hi < nh {
      let hk = vec.get(wf.hooks, hi);
      hk(sname, cur);
      hi = hi + 1
    };
    let f = vec.get(wf.steps, i);
    cur = f(cur);
    i = i + 1
  };
  record[ res: cur, ran: vec.to_array(ran) ]
};

export new, step, step_if, map_step, map_step_if, on_step, compose, names, len, run, run_trace, pure_new, pure_step, pure_step_if, pure_on_step, pure_compose, pure_run, pure_names, pure_len, pure_run_trace;
