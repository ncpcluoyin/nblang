;; stage1/nblc.mud — stage1 入口：命令行、流水线装配、写输出
;; （spec/04-interfaces.md §3、§8）
;;
;; 目标（S1，spec/06-roadmap.md）：用 nblang 重写编译器，与 stage0 做
;; fixpoint —— 同一份源码产出逐字节相同的 C。因此命令行、输出格式、消息文本
;; 都要和 stage0（stage0/nblc.py）对齐，不是"差不多就行"。
;;
;; 阶段顺序（04 §3 固定）：
;;     scan →（逐模块）read / tokenize / parse → resolve → lower → emit → 写输出
;;
;; 依赖：std/core/{io,string,fs,vec,array}，stage1/{diag,lexer,modules,parser,
;;       lower,emit_c}。依赖方向自上而下（03 §5）：本文件在最上层。
;;
;; 与 stage0 的对照点（README 有完整表）：
;;   命令行/退出码 -> stage0/nblc.py
;;   -tokens/-ast  -> _dump_tokens / _dump_ast
;;   -deps         -> _dump_deps
;;   -ir           -> compile_file(mode="ir")
;;   默认编译      -> compile_file(mode="c") + _write_c

let io     = import("std/core/io");
let string = import("std/core/string");
let fs     = import("std/core/fs");
let vec    = import("std/core/vec");
let array  = import("std/core/array");

let diag    = import("diag");
let lexer   = import("lexer");
let modules = import("modules");
let parser  = import("parser");
let lower   = import("lower");
let emit_c  = import("emit_c");
let emit_ir = import("emit_ir");
let util    = import("util");
let typecheck = import("typecheck");

;; 与 stage0 共用版本号（04 §8 的 -v 输出必须能对上），源头是 stage0/util.py
;; 的 VERSION；stage0 升版本时这里跟着改。
let VERSION = util.VERSION;

;; -h 的完整帮助文本（04 §8）。stage0 用 argparse 生成；stage1 没有 argparse，
;; 这里把 stage0 的**原文**逐行抄下来（连 "stage0" 这个词也保留），目的是让
;; 两个实现的 `-h` 输出逐字节相同。到 S2 删掉 stage0 时再把文案里的 stage0
;; 改成中性的说法——那时它才是产品。
;; 行宽是 argparse 在 80 列下的折行结果，改动任何一行都会让 diff 出现噪声。
let USAGE_LINES<arr<str>> = [
  "usage: nblc [-h] [-tokens | -ast | -ir | -S | -c] [-I DIR] [-deps]",
  "            [--release] [-o PATH] [-v] [-V]",
  "            [file.mud]",
  "",
  "nblang stage0 compiler: .mud -> C source. nblc never invokes a C compiler.",
  "",
  "positional arguments:",
  "  file.mud           entry file: the starting point for module scanning (the",
  "                     entry module itself is the one exporting main)",
  "",
  "options:",
  "  -h, --help         show this help message and exit",
  "  -tokens            print the token stream and exit",
  "  -ast               print the AST in compact form and exit",
  "  -ir                print the lowered IR (09-lowering.md §9) and exit",
  "  -S                 emit assembly (not implemented until S5)",
  "  -c                 front-end only: scan/parse/validate, emit nothing",
  "  -I DIR             add a module search directory (repeatable)",
  "  -deps              print the module dependency graph and exit",
  "  --release          omit panic location instrumentation (09 §6.1)",
  "  -o, --output PATH  write the generated C to PATH (nblc never produces an",
  "                     executable; use build.py or cc for that)",
  "  -v, --version      print version and exit",
  "  -V, --verbose      enable debug messages on stderr"
];

;; 命令行解析结果（04 §8）：
;;   mode    五种前端模式之一（"-tokens"/"-ast"/"-ir"/"-S"/"-c"）或 null；
;;   deps    -deps 开关；
;;   verbose -V 调试开关；
;;   version / help  -v / -h；
;;   output  -o 的路径，没给是 null（写 stdout）；
;;   source  唯一的源文件；
;;   includes -I 的目录，按出现顺序。
let options = lmb (let mode<str>, let deps<int>, let release<int>,
                   let verbose<int>, let version<int>, let help<int>,
                   let output<str>, let source<str>, let includes<arr<str>>,
                   let lib<int>, let strict<int>)
  <record[mode:str, deps:int, release:int, verbose:int, version:int, help:int, output:str, source:str, includes:arr<str>, lib:int, strict:int]> {
  record[ mode: mode, deps: deps, release: release, verbose: verbose,
          version: version, help: help, output: output, source: source,
          includes: includes, lib: lib, strict: strict ]
};

;; s 是否以 tail 结尾（04 §8：源文件必须以 .mud 结尾）。str 与 arr 都能用
;; array.len / array.slice，这里直接按字节比较。
let has_suffix = lmb (let s<str>, let tail<str>)<int> {
  let n = array.len(s);
  let m = array.len(tail);
  if n < m { 0 } else { if array.slice(s, n - m, n) == tail { 1 } else { 0 } }
};

;; 同上，但大小写不敏感（stage0 对 -o 的后缀检查用 lower().endswith(".c")）。
let has_suffix_ci = lmb (let s<str>, let tail<str>)<int> {
  let n = array.len(s);
  let m = array.len(tail);
  if n < m { return 0 };
  var i = 0;
  while i < m {
    var a = array.at(s, n - m + i);
    var b = array.at(tail, i);
    if a >= 65 and a <= 90 { a = a + 32 };      ;; ASCII 小写化
    if b >= 65 and b <= 90 { b = b + 32 };
    if a != b { return 0 };
    i = i + 1
  };
  1
};

;; 是不是选项：以 '-' 开头且不是单独的 "-"（单个 "-" 按位置参数处理，
;; 与 argparse 的行为一致）。
let is_flag = lmb (let a<str>)<int> {
  if array.len(a) <= 1 {
    0
  } else {
    if string.find(a, "-", 0) == 0 { 1 } else { 0 }
  }
};

;; -h：完整帮助写到 stdout，退 0（04 §8）。
let print_usage = lmb ()<null> {
  io.write(io.stdout, string.format("{}\n", [string.join(USAGE_LINES, "\n")]));
  io.exit(0)
};

;; -v：版本号写到 stdout，退 0（04 §8）。
let print_version = lmb ()<null> {
  io.write(io.stdout, string.format("nblc {}\n", [VERSION]));
  io.exit(0)
};

;; s 是否以 prefix 开头。
let has_prefix = lmb (let s<str>, let prefix<str>)<int> {
  let m = array.len(prefix);
  if array.len(s) < m { return 0 };
  if string.slice(s, 0, m) == prefix { 1 } else { 0 }
};

;; argparse 出错时的固定形状（04 §8）：
;;   <三行 usage>
;;   nblc: error: <msg>
;; 写完退 2。注意它**不**打汇总行（那是 messages.error 的形状，usage 参数
;; 解析错误由 argparse 直接退，走不到 nblc 的 main）。
let __usage_block = lmb ()<null> {
  io.write(io.stderr, string.format("{}\n{}\n{}\n",
                                    [array.at(USAGE_LINES, 0),
                                     array.at(USAGE_LINES, 1),
                                     array.at(USAGE_LINES, 2)]))
};

let __argparse_fail = lmb (let msg<str>)<null> {
  __usage_block();
  io.write(io.stderr, string.format("nblc: error: {}\n", [msg]));
  io.exit(2)
};

;; 取一个选项的值（-I/-o 后面那个）。缺失或"看起来还是选项"都按 argparse
;; 报 `argument <opt>: expected one argument`。
let __option_value = lmb (let argv<arr<str>>, let index<int>, let opt<str>)<str> {
  let next = index + 1;
  if next >= array.len(argv) {
    __argparse_fail(string.format("argument {}: expected one argument", [opt]))
  };
  let value = argv[next];
  if is_flag(value) == 1 {
    __argparse_fail(string.format("argument {}: expected one argument", [opt]))
  };
  value
};

;; 解析命令行（04 §8）。正常返回 options 记录；用法错误按 argparse 的形状
;; 写 stderr 后退 2。
;;
;; 这里刻意模仿 argparse 的几条行为（tests 不覆盖，但 "命令行一致" 是 S1
;; 的契约）：
;;   * -h/--help 一出现就打印帮助并退 0，后面的参数不再校验；
;;   * -tokens/-ast/-ir/-S/-c 互斥：第二个报
;;     `argument <新>: not allowed with argument <旧>`；
;;   * -I/-o 缺值报 `expected one argument`；
;;   * 不认识的选项与多余的 positional 收集起来，最后一次性报
;;     `unrecognized arguments: …`（按出现顺序，空格分隔）；
;;   * `--` 之后一律当 positional；单独一个 "-" 也是 positional；
;;   * -Ifoo / -ofoo / --output=PATH 这类连写形式也认。
;; 不支持 argparse 的长选项前缀缩写（--vers），那是 argparse 的小彩蛋，
;; 不值得为它复制一套前缀匹配。
let parse_args = lmb (let argv<arr<str>>)
  <record[mode:str, deps:int, release:int, verbose:int, version:int, help:int, output:str, source:str, includes:arr<str>, lib:int, strict:int]> {
  var mode<str> = "";
  var deps<int> = 0;
  var release<int> = 0;
  var verbose<int> = 0;
  var version<int> = 0;
  var help<int> = 0;
  var output<str> = "";
  var source<str> = "";
  var lib<int> = 0;
  var strict<int> = 2;
  let includes<vec<str>> = vec.new();
  let extras<vec<str>> = vec.new();          ;; unrecognized arguments
  var end_options<int> = 0;
  var i<int> = 0;
  while i < array.len(argv) {
    let a<str> = argv[i];
    if end_options == 1 {
      if source == "" { source = a } else { vec.push(extras, a) };
      i = i + 1
    } else if a == "--" {
      end_options = 1;
      i = i + 1
    } else if a == "-h" or a == "--help" {
      help = 1;
      print_usage()                ;; 直接退 0，后面的参数不再看
    } else if a == "-v" or a == "--version" {
      version = 1;
      i = i + 1
    } else if a == "-V" or a == "--verbose" {
      verbose = 1;
      i = i + 1
    } else if a == "-deps" {
      deps = 1;
      i = i + 1
    } else if a == "--release" {
      ;; 09 §6.1 / 04 §8：不生成 panic 位置插桩。默认（无此开关）与 stage0 相同。
      release = 1;
      i = i + 1
    } else if a == "--lib" {
      lib = 1;
      i = i + 1
    } else if a == "--strict" {
      strict = 2;
      i = i + 1
    } else if a == "--loose" {
      strict = 0;
      i = i + 1
    } else if a == "--strict-std" {
      strict = 2;
      i = i + 1
    } else if a == "-tokens" or a == "-ast" or a == "-ir" or a == "-S"
              or a == "-c" {
      ;; 同一个 flag 重复给是合法的（argparse 的互斥组只挡**不同**的 flag）。
      if mode != "" and mode != a {
        __argparse_fail(string.format(
          "argument {}: not allowed with argument {}", [a, mode]))
      };
      mode = a;
      i = i + 1
    } else if a == "-I" {
      vec.push(includes, __option_value(argv, i, "-I"));
      i = i + 2
    } else if has_prefix(a, "-I") == 1 and array.len(a) > 2 {
      ;; 连写：-Ifoo
      vec.push(includes, string.slice(a, 2, array.len(a)));
      i = i + 1
    } else if a == "-o" or a == "--output" {
      output = __option_value(argv, i, "-o/--output");
      i = i + 2
    } else if has_prefix(a, "--output=") == 1 {
      output = string.slice(a, 9, array.len(a));
      i = i + 1
    } else if has_prefix(a, "-o") == 1 and array.len(a) > 2 {
      ;; 连写：-ofoo
      output = string.slice(a, 2, array.len(a));
      i = i + 1
    } else if is_flag(a) == 1 {
      ;; 不认识的选项（argparse 会继续解析，最后统一报）
      vec.push(extras, a);
      i = i + 1
    } else {
      if source == "" { source = a } else { vec.push(extras, a) };
      i = i + 1
    }
  };
  if vec.len(extras) > 0 {
    __argparse_fail(string.format("unrecognized arguments: {}",
                                  [string.join(vec.to_array(extras), " ")]))
  };
  options(mode, deps, release, verbose, version, help, output, source,
          vec.to_array(includes), lib, strict)
};

;; 读入口文件。stage0 用 OSError 的 strerror 拼原因，语言层拿不到 errno，
;; 这里只说"读不了"（TODO：S1 时与 stage0 的诊断文本对齐）。
let read_source = lmb (let path<str>)<str> {
  if fs.file_exists(path) == 0 {
    diag.error(string.format("cannot read '{}'",
                             [modules.entry_module_name(path)]))
  };
  fs.read_file(path)
};

;; -tokens：每行 `<kind> <text> @<line>:<col>`（04 §5）。
;; token 的 file 字段是**模块显示名**（04 §1），不是命令行路径；诊断里
;; 出现的也必须是它，所以先算出来再交给 lexer。
let dump_tokens = lmb (let source<str>)<null> {
  let text = read_source(source);
  let display = modules.entry_module_name(source);
  let tokens = lexer.tokenize(text, display, 0);
  diag.debug(string.format("tokens: {} (including EOF)", [array.len(tokens)]));
  var i = 0;
  while i < array.len(tokens) {
    io.say(lexer.format_token(array.at(tokens, i)));
    i = i + 1
  }
};

;; -ast：与源码同形的紧凑形式，一条语句一行（04 §5）。
let dump_ast = lmb (let source<str>)<null> {
  let text = read_source(source);
  let display = modules.entry_module_name(source);
  let tokens = lexer.tokenize(text, display, 0);
  let module_ast = parser.parse(tokens, display);
  diag.debug(string.format("ast: {} top-level statements",
                           [array.len(module_ast.statements)]));
  io.write(io.stdout, parser.format_ast(module_ast))
};

;; -deps：每行 `<模块名>: <依赖>...`，依赖按出现顺序；没有依赖写 "-"（08 §6）。
;; 注意 -deps **不要求 main**：入口为 null 也照样打印全部可达模块。
let dump_deps = lmb (let source<str>, let includes<arr<str>>)<null> {
  let graph = modules.scan(source, includes);
  let order = modules.resolve(graph);
  diag.debug(string.format("deps: {} module(s)", [array.len(order)]));
  var i = 0;
  while i < array.len(order) {
    let m = array.at(order, i);
    let deps = if array.len(m.deps) == 0 { "-" } else { string.join(m.deps, ", ") };
    io.say(string.format("{}: {}", [m.display, deps]));
    i = i + 1
  };
  ;; stage0 的 _dump_deps 在打印后调用 messages.summary()：成功时一般没有
  ;; 输出，但一旦有 warning（比如将来扫描期加警告）汇总行必须出现。
  diag.summary()
};

;; 前端：scan → resolve → 入口判定 → 逐模块 parse → validate。
;; 返回 record[order, entry]；失败即中止（01 §9），不累积错误。
let run_frontend = lmb (let source<str>, let includes<arr<str>>, let need_main<int>, let strict<int>)<record[order:arr<record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int]>, entry:record[name:str, display:str, path:str, file_id:int, exports:arr<str>, deps:arr<str>, tokens:arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>, ast:record[file:str, statements:arr<Node>], headers:arr<str>, links:arr<str>, top_bindings:arr<str>, dep_locs:map<str,record[line:int, col:int]>, import_bindings:map<str,str>, dep_infos:map<str,str>, alias_names:arr<str>, has_export:int], types:record[node_count:int, concrete_nodes:int, full_nodes:int, fn_all:int, fn_full:int, errors:int, exprs:int, binds:int, calls:int, fields:int, lams:int, mismatches:int, hard_errors:int, hard_lines:arr<str>, auto_types:map<str,arr<arr<str>>>, error_lines:arr<str>, field_types:map<str,int>]]> {
  let graph = modules.scan(source, includes);
  let order = modules.resolve(graph);
  var i = 0;
  while i < array.len(order) {
    let m = array.at(order, i);
    let toks = m.tokens;
    m.ast = parser.parse(toks, m.display);
    m.tokens = [];
    diag.debug(string.format("parse: {} -> {} top-level statements",
                             [m.display, array.len(m.ast.statements)]));
    i = i + 1
  };
  let entry = if need_main == 1 {
    modules.require_entry(graph)
  } else {
    array.at(order, array.len(order) - 1)
  };
  diag.debug(string.format("scan: {} reachable module(s), entry={}",
                           [array.len(order), entry.display]));
  modules.validate(graph, order, entry);
  let tinfo = typecheck.analyze(order, strict);
  diag.debug(string.format("types: {} nodes, {} concrete, {} fn {}/{}",
                           [tinfo.node_count, tinfo.concrete_nodes,
                            tinfo.full_nodes, tinfo.fn_full, tinfo.fn_all]));
  if tinfo.hard_errors > 0 {
    var he = 0;
    while he < array.len(tinfo.hard_lines) {
      diag.report(array.at(tinfo.hard_lines, he));
      he = he + 1
    };
    diag.finish(1)
  };
  record[ order: order, entry: entry, types: tinfo ]
};

;; 写 C 输出：给了 -o 写文件（并写 `<输出>.libs`），否则写 stdout（04 §8）。
;;
;; links 是 c_link 的并集，nbrt 在第 0 位（09 §8）。两条路径的差别是
;; stage0 _write_c 的两个分支：
;;   * -o：写 C 到文件，把 "-l<名>" 逐行写进 <输出>.libs；
;;   * stdout：没有"输出旁边的文件"，只在 stderr 用 note 提示第三方库
;;     （nbrt 是运行时本身，构建脚本总会单独链它，不刷存在感）。
let write_c = lmb (let text<str>, let output<str>, let links<arr<str>>)<null> {
  if output == "" {
    io.write(io.stdout, text);
    diag.debug(string.format("wrote C to stdout ({} chars)", [array.len(text)]));
    let external<vec<str>> = vec.new();
    var i = 0;
    while i < array.len(links) {
      let link = array.at(links, i);
      if link != "nbrt" { vec.push(external, link) };
      i = i + 1
    };
    if vec.len(external) > 0 {
      let flags<arr<str>> = array.filled(vec.len(external), "");
      var j = 0;
      while j < vec.len(external) {
        array.set_at(flags, j, string.format("-l{}", [vec.get(external, j)]));
        j = j + 1
      };
      diag.note(string.format(
        "c_link libraries are not written when output is stdout: {}",
        [string.join(flags, ", ")]))
    }
  } else {
    ;; nblc 从不调 cc（04 §3）：把 -o 写成 .exe 是最常见的误会，提前警告。
    if has_suffix_ci(output, ".c") == 0 {
      diag.warning(string.format(
        "nblc only emits C source: '{}' will be a C file, not an executable; use build.py or cc", [output]))
    };
    fs.write_file(output, text);
    diag.debug(string.format("wrote C to {}", [output]));
    ;; .libs：每行一个 -l<名字>，顺序与 links 相同（nbrt 在最前）。
    ;; 空 links 时 stage0 会删掉旧的 .libs；语言层没有删文件的原语，
    ;; 而 links 恒含 nbrt（非空），所以这条清理路径不会走到（README 已记）。
    if array.len(links) > 0 {
      let lines<arr<str>> = array.filled(array.len(links), "");
      var k = 0;
      while k < array.len(links) {
        array.set_at(lines, k, string.format("-l{}", [array.at(links, k)]));
        k = k + 1
      };
      fs.write_file(string.format("{}.libs", [output]),
                    string.format("{}\n", [string.join(lines, "\n")]))
    }
  }
};

;; -c：只跑前端，不产出任何文件，成功退 0（04 §8）。
let run_check = lmb (let source<str>, let includes<arr<str>>, let strict<int>)<null> {
  let front = run_frontend(source, includes, 1, strict);
  diag.debug(string.format("front-end check: ok, {} module(s)",
                           [array.len(front.order)]));
  diag.summary();
  io.exit(0)
};

;; -ir：前端 + 降级，然后打印 09 §9 的文本（不产出 C）。（S3 之前也用它
;; 做降级快照；04 §8 的 -ir 就是"供快照测试"。）
let run_ir = lmb (let source<str>, let includes<arr<str>>, let release<int>, let strict<int>)<null> {
  let front = run_frontend(source, includes, 1, strict);
  let lowered = lower.lower(front.order, release, front.types.field_types, front.types.auto_types);
  let text = emit_ir.generate_nbir(front.order, lowered);
  io.write(io.stdout, text);
  diag.debug(string.format("ir: {} chars", [array.len(text)]));
  diag.summary()
};

;; 默认：完整流水线 scan → parse → resolve → lower → emit → 写输出。
;; search_paths 既给模块扫描用，也给 emit 找 runtime/nbrt.h 用（见 emit_c.mud）。
let run_compile = lmb (let source<str>, let includes<arr<str>>, let output<str>, let release<int>, let strict<int>)<null> {
  let search_paths = modules.build_search_path(source, includes);
  let front = run_frontend(source, includes, 1, strict);
  diag.debug(string.format("lower: {} module(s), release={}",
                           [array.len(front.order), release]));
  let lowered = lower.lower(front.order, release, front.types.field_types, front.types.auto_types);
  var di = 0;
  while di < array.len(lowered) {
    let lm = array.at(lowered, di);
    lm.init.ir = [];
    var fi = 0;
    while fi < array.len(lm.fns) {
      let lf = array.at(lm.fns, fi);
      lf.ir = [];
      fi = fi + 1
    };
    di = di + 1
  };
  let emitted = emit_c.generate_c(front.order, lowered, search_paths, 0);
  write_c(emitted.text, output, emitted.links);
  diag.summary()
};

let run_compile_lib = lmb (let source<str>, let includes<arr<str>>, let output<str>, let release<int>, let strict<int>)<null> {
  let search_paths = modules.build_search_path(source, includes);
  let front = run_frontend(source, includes, 0, strict);
  let lowered = lower.lower(front.order, release, front.types.field_types, front.types.auto_types);
  var di = 0;
  while di < array.len(lowered) {
    let lm = array.at(lowered, di);
    lm.init.ir = [];
    var fi = 0;
    while fi < array.len(lm.fns) {
      let lf = array.at(lm.fns, fi);
      lf.ir = [];
      fi = fi + 1
    };
    di = di + 1
  };
  let emitted = emit_c.generate_c(front.order, lowered, search_paths, 1);
  if output == "" {
    diag.usage_error("--lib requires -o PATH")
  };
  write_c(emitted.text, output, emitted.links);
  var hpath = string.format("{}.h", [output]);
  if has_suffix_ci(output, ".c") == 1 {
    hpath = string.format("{}.h", [string.slice(output, 0, array.len(output) - 2)])
  };
  fs.write_file(hpath, emitted.header);
  diag.summary()
};

;; 入口（08 §2.1：可达模块里唯一导出 main 的那个）。
let main = lmb ()<null> {
  let opts = parse_args(io.arguments());
  diag.set_debug(opts.verbose);
  diag.debug(string.format("nblc {} (stage1)", [VERSION]));

  if opts.help == 1 { print_usage() };
  if opts.version == 1 { print_version() };

  ;; -S 到 S5 才定义；stage0 在 04 §8 里就是报"尚未实现"。
  if opts.mode == "-S" { diag.not_implemented("-S") };

  ;; 源文件的三种用法错误（与 stage0 的检查顺序一致）。
  if opts.source == "" { diag.usage_error("missing source file") };
  if fs.file_exists(opts.source) == 0 {
    diag.usage_error(string.format("no such file: {}", [opts.source]))
  };
  if has_suffix(opts.source, ".mud") == 0 {
    diag.usage_error(string.format("{}: unknown file suffix (expected .mud)",
                                   [opts.source]))
  };

  ;; 模式分发。顺序与 stage0 一致：-tokens / -ast 先于 -deps，-deps 先于
  ;; -c 与 -ir。
  if opts.lib == 1 {
    run_compile_lib(opts.source, opts.includes, opts.output, opts.release, opts.strict)
  } else if opts.mode == "-tokens" {
    dump_tokens(opts.source)
  } else if opts.mode == "-ast" {
    dump_ast(opts.source)
  } else if opts.deps == 1 {
    dump_deps(opts.source, opts.includes)
  } else if opts.mode == "-ir" {
    run_ir(opts.source, opts.includes, opts.release, opts.strict)
  } else if opts.mode == "-c" {
    run_check(opts.source, opts.includes, opts.strict)
  } else {
    run_compile(opts.source, opts.includes, opts.output, opts.release, opts.strict)
  }
};

export main;
