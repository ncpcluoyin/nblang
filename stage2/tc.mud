;; stage1/tc.mud — 独立类型推断驱动（T2a 开发工具，不属于默认 nblc 流水线）
;;
;; 为什么独立：T2a 只产出"类型信息"，还没有消费方（T3 优化未接），而把
;; typecheck.mud 编进 nblc 会让默认自编译多编译 1000 行源码（+29 ms / +25 MB
;; 峰值，护栏从 39% 掉到 48%）。所以它在 T3 真正用起来之前不进默认编译器，
;; 用本入口手动跑：
;;
;;   nblc stage1/tc.mud -I . -o build/tc.c && cc build/tc.c build/libnbrt.a ...
;;   build/tc tests/cases/arith.mud -I .
;;
;; 输出：类型推断摘要（与 T2a 一致的统计）与错误列表。

let io     = import("std/core/io");
let string = import("std/core/string");
let vec    = import("std/core/vec");
let array  = import("std/core/array");
let modules = import("modules");
let parser  = import("parser");
let typecheck = import("typecheck");

let main = lmb ()<null> {
  let args = io.arguments();
  var source<str> = "";
  let includes<vec<str>> = vec.new();
  var i = 0;
  while i < array.len(args) {
    let a = array.at(args, i);
    if a == "-I" and i + 1 < array.len(args) {
      vec.push(includes, array.at(args, i + 1));
      i = i + 2
    } else if a == "-I" {
      i = i + 1
    } else if source == "" {
      source = a;
      i = i + 1
    } else {
      i = i + 1
    }
  };
  if source == "" {
    io.write(io.stderr, "usage: tc [-I DIR]... file.mud\n");
    io.exit(2)
  };
  let inc = vec.to_array(includes);
  let graph = modules.scan(source, inc);
  let order = modules.resolve(graph);
  let entry = modules.require_entry(graph);
  var k = 0;
  while k < array.len(order) {
    let m = array.at(order, k);
    m.ast = parser.parse(m.tokens, m.display);
    m.tokens = [];
    k = k + 1
  };
  modules.validate(graph, order, entry);
  let res = typecheck.analyze(order, 0);
  io.write(io.stderr, string.format(
    "types: errors={} nodes={} concrete={} full={} fn={}/{} exprs={} binds={} calls={} fields={} lams={} mismatches={}\n",
    [res.errors, res.node_count, res.concrete_nodes, res.full_nodes,
     res.fn_full, res.fn_all, res.exprs, res.binds,
     res.calls, res.fields, res.lams, res.mismatches]));
  var e = 0;
  while e < array.len(res.error_lines) and e < 40 {
    io.write(io.stderr, string.format("  {}\n", [array.at(res.error_lines, e)]));
    e = e + 1
  };
  io.exit(0)
};

export main;
