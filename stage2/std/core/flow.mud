;; std/core/flow.mud — 运行时可拼装方法链 / Workflow（v4）
;;
;; 支持运行时动态增删步骤、条件拼装、子链复合、观测钩子与 Result 短路传播。
let vec = import("std/core/vec");
let array = import("std/core/array");
let result = import("std/core/result");
let option = import("std/core/option");
let io = import("std/core/io");

let Flow<Ctx, E><type> = record[names:vec<str>, steps:vec<fn(Ctx)<Result<Ctx, E>>>, hooks:vec<fn(str, Ctx)<null>>, __call:fn(Ctx)<Result<Ctx, E>>];
let PureFlow<Ctx><type> = record[names:vec<str>, steps:vec<fn(Ctx)<Ctx>>, hooks:vec<fn(str, Ctx)<null>>, __call:fn(Ctx)<Ctx>];
let IoHandle<In, Out><type> = record[read:fn()<Option<In>>, write:fn(Out)<null>];
let IoFlow<Ctx, In, Out, E><type> = record[names:vec<str>, steps:vec<fn(Ctx, IoHandle<In, Out>)<Result<Ctx, E>>>, hooks:vec<fn(str, Ctx)<null>>, read:fn()<Option<In>>, write:fn(Out)<null>, __call:fn(Ctx)<Result<Ctx, E>>];

let new = lmb<Ctx, E>()<Flow<Ctx, E>> {
  let ns<vec<str>> = vec.new();
  let ss<vec<fn(Ctx)<Result<Ctx, E>>>> = vec.new();
  let hs<vec<fn(str, Ctx)<null>>> = vec.new();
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

let step = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let name<str>, let f<fn(Ctx)<Result<Ctx, E>>>)<Flow<Ctx, E>> {
  vec.push(wf.names, name);
  vec.push(wf.steps, f);
  wf
};

let step_if = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let cond<int>, let name<str>, let f<fn(Ctx)<Result<Ctx, E>>>)<Flow<Ctx, E>> {
  if cond != 0 {
    vec.push(wf.names, name);
    vec.push(wf.steps, f)
  };
  wf
};

let on_step = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let hook<fn(str, Ctx)<null>>)<Flow<Ctx, E>> {
  vec.push(wf.hooks, hook);
  wf
};

let compose = lmb<Ctx, E>(let a<Flow<Ctx, E>>, let b<Flow<Ctx, E>>)<Flow<Ctx, E>> {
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

let names = lmb<Ctx, E>(let wf<Flow<Ctx, E>>)<arr<str>> {
  vec.to_array(wf.names)
};

let len = lmb<Ctx, E>(let wf<Flow<Ctx, E>>)<int> {
  vec.len(wf.steps)
};

let run = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let init<Ctx>)<Result<Ctx, E>> {
  let f = wf.__call;
  f(init)
};

let run_trace = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let init<Ctx>)<record[res:Result<Ctx, E>, ran:arr<str>, failed_at:str]> {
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

let map_step = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let name<str>, let f<fn(Ctx)<Ctx>>)<Flow<Ctx, E>> {
  let wrapped = lmb (let x<Ctx>)<Result<Ctx, E>> { result.ok<Ctx, E>(f(x)) };
  step<Ctx, E>(wf, name, wrapped)
};

let map_step_if = lmb<Ctx, E>(let wf<Flow<Ctx, E>>, let cond<int>, let name<str>, let f<fn(Ctx)<Ctx>>)<Flow<Ctx, E>> {
  if cond != 0 {
    let wrapped = lmb (let x<Ctx>)<Result<Ctx, E>> { result.ok<Ctx, E>(f(x)) };
    step<Ctx, E>(wf, name, wrapped)
  };
  wf
};

let pure_new = lmb<Ctx>()<PureFlow<Ctx>> {
  let ns<vec<str>> = vec.new();
  let ss<vec<fn(Ctx)<Ctx>>> = vec.new();
  let hs<vec<fn(str, Ctx)<null>>> = vec.new();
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

let pure_step = lmb<Ctx>(let wf<PureFlow<Ctx>>, let name<str>, let f<fn(Ctx)<Ctx>>)<PureFlow<Ctx>> {
  vec.push(wf.names, name);
  vec.push(wf.steps, f);
  wf
};

let pure_step_if = lmb<Ctx>(let wf<PureFlow<Ctx>>, let cond<int>, let name<str>, let f<fn(Ctx)<Ctx>>)<PureFlow<Ctx>> {
  if cond != 0 {
    vec.push(wf.names, name);
    vec.push(wf.steps, f)
  };
  wf
};

let pure_on_step = lmb<Ctx>(let wf<PureFlow<Ctx>>, let hook<fn(str, Ctx)<null>>)<PureFlow<Ctx>> {
  vec.push(wf.hooks, hook);
  wf
};

let pure_compose = lmb<Ctx>(let a<PureFlow<Ctx>>, let b<PureFlow<Ctx>>)<PureFlow<Ctx>> {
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

let pure_run = lmb<Ctx>(let wf<PureFlow<Ctx>>, let init<Ctx>)<Ctx> {
  let f = wf.__call;
  f(init)
};

let pure_names = lmb<Ctx>(let wf<PureFlow<Ctx>>)<arr<str>> {
  vec.to_array(wf.names)
};

let pure_len = lmb<Ctx>(let wf<PureFlow<Ctx>>)<int> {
  vec.len(wf.steps)
};

let pure_run_trace = lmb<Ctx>(let wf<PureFlow<Ctx>>, let init<Ctx>)<record[res:Ctx, ran:arr<str>]> {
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

export new, step, step_if, map_step, map_step_if, on_step, compose, names, len, run, run_trace, pure_new, pure_step, pure_step_if, pure_on_step, pure_compose, pure_run, pure_names, pure_len, pure_run_trace, IoHandle, IoFlow, empty_read, empty_write, stream_reader, stream_writer, io_new, bind_in, bind_out, with_io, io_step, io_step_if, io_map_step, io_on_step, io_compose, io_names, io_len, io_run, io_run_trace;

;; ── 预绑定 I/O 执行流（IoFlow）────────────────────────────────────────────
;; 强类型函数字段封装输入/输出端，零虚表；执行到具体步骤时按需显式读写，
;; 每一步显式返回下一步的 Result<Ctx, E> 状态。

let empty_read = lmb<In>()<Option<In>> {
  option.none<In>()
};

let empty_write = lmb<Out>(let v<Out>)<null> {
  null
};

let stream_reader = lmb (let s<record[fd: int]>)<fn()<Option<str>>> {
  lmb ()<Option<str>> {
    io.read_line_opt(s)
  }
};

let stream_writer = lmb (let s<record[fd: int]>)<fn(str)<null>> {
  lmb (let text<str>)<null> {
    io.write(s, text)
  }
};

let __make_io_call = lmb<Ctx, In, Out, E>(
  let ns<vec<str>>,
  let ss<vec<fn(Ctx, IoHandle<In, Out>)<Result<Ctx, E>>>>,
  let hs<vec<fn(str, Ctx)<null>>>,
  let r<fn()<Option<In>>>,
  let w<fn(Out)<null>>
)<fn(Ctx)<Result<Ctx, E>>> {
  let h<IoHandle<In, Out>> = record[ read: r, write: w ];
  lmb (let init<Ctx>)<Result<Ctx, E>> {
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
      let res = f(cur, h);
      if result.is_err(res) == 1 {
        return res
      };
      cur = result.unwrap(res);
      i = i + 1
    };
    result.ok<Ctx, E>(cur)
  }
};

let io_new = lmb<Ctx, In, Out, E>(let r<fn()<Option<In>>>, let w<fn(Out)<null>>)<IoFlow<Ctx, In, Out, E>> {
  let ns<vec<str>> = vec.new();
  let ss<vec<fn(Ctx, IoHandle<In, Out>)<Result<Ctx, E>>>> = vec.new();
  let hs<vec<fn(str, Ctx)<null>>> = vec.new();
  let call_fn = __make_io_call<Ctx, In, Out, E>(ns, ss, hs, r, w);
  record[ names: ns, steps: ss, hooks: hs, read: r, write: w, __call: call_fn ]
};

let with_io = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let r<fn()<Option<In>>>, let w<fn(Out)<null>>)<IoFlow<Ctx, In, Out, E>> {
  let call_fn = __make_io_call<Ctx, In, Out, E>(wf.names, wf.steps, wf.hooks, r, w);
  record[ names: wf.names, steps: wf.steps, hooks: wf.hooks, read: r, write: w, __call: call_fn ]
};

let bind_in = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let r<fn()<Option<In>>>)<IoFlow<Ctx, In, Out, E>> {
  with_io<Ctx, In, Out, E>(wf, r, wf.write)
};

let bind_out = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let w<fn(Out)<null>>)<IoFlow<Ctx, In, Out, E>> {
  with_io<Ctx, In, Out, E>(wf, wf.read, w)
};

let io_step = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let name<str>, let f<fn(Ctx, IoHandle<In, Out>)<Result<Ctx, E>>>)<IoFlow<Ctx, In, Out, E>> {
  vec.push(wf.names, name);
  vec.push(wf.steps, f);
  wf
};

let io_step_if = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let cond<int>, let name<str>, let f<fn(Ctx, IoHandle<In, Out>)<Result<Ctx, E>>>)<IoFlow<Ctx, In, Out, E>> {
  if cond != 0 {
    vec.push(wf.names, name);
    vec.push(wf.steps, f)
  };
  wf
};

let io_map_step = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let name<str>, let f<fn(Ctx, IoHandle<In, Out>)<Ctx>>)<IoFlow<Ctx, In, Out, E>> {
  let wrapped = lmb (let x<Ctx>, let h<IoHandle<In, Out>>)<Result<Ctx, E>> {
    result.ok<Ctx, E>(f(x, h))
  };
  io_step<Ctx, In, Out, E>(wf, name, wrapped)
};

let io_on_step = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let hook<fn(str, Ctx)<null>>)<IoFlow<Ctx, In, Out, E>> {
  vec.push(wf.hooks, hook);
  wf
};

let io_compose = lmb<Ctx, In, Out, E>(let a<IoFlow<Ctx, In, Out, E>>, let b<IoFlow<Ctx, In, Out, E>>)<IoFlow<Ctx, In, Out, E>> {
  let out = io_new<Ctx, In, Out, E>(a.read, b.write);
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

let io_names = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>)<arr<str>> {
  vec.to_array(wf.names)
};

let io_len = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>)<int> {
  vec.len(wf.steps)
};

let io_run = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let init<Ctx>)<Result<Ctx, E>> {
  let f = wf.__call;
  f(init)
};

let io_run_trace = lmb<Ctx, In, Out, E>(let wf<IoFlow<Ctx, In, Out, E>>, let init<Ctx>)<record[res:Result<Ctx, E>, ran:arr<str>, failed_at:str]> {
  let h<IoHandle<In, Out>> = record[ read: wf.read, write: wf.write ];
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
    let r = f(cur, h);
    if result.is_err(r) == 1 {
      return record[ res: r, ran: vec.to_array(ran), failed_at: sname ]
    };
    cur = result.unwrap(r);
    i = i + 1
  };
  record[ res: result.ok<Ctx, E>(cur), ran: vec.to_array(ran), failed_at: "" ]
};
