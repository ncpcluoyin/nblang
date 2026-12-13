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
;; 当前是骨架：
;;   * 命令行解析、-h/-v/用法错误已经能用，退出码与 stage0 一致（04 §8）：
;;     成功 0、源码错误 1、用法错误与尚未实现 2；
;;   * 词法/语法/模块扫描/降级/生成五个阶段是各模块里的 stub，走到就报
;;     "nblc: error: <what> is not implemented yet" 并退 2；
;;   * 因此 -c / -tokens / -ast / -deps / 默认编译都会停在第一个未实现阶段。
;;
;; 依赖：std/core/{io,string,fs,vec,array}，stage1/{diag,lexer,modules,parser,
;;       lower,emit_c}。依赖方向自上而下（03 §5）：本文件在最上层。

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
let util = import("util");

;; 与 stage0 共用版本号（04 §8 的 -v 输出必须能对上），源头是 stage0/util.py
;; 的 VERSION；stage0 升版本时这里跟着改。
let VERSION = util.VERSION;

;; 用法行（04 §8）。stage0 用 argparse 打印完整帮助；stage1 先给一行用法，
;; S1 收尾时再补齐（见 README 的 TODO）。
let USAGE = "usage: nblc [-tokens|-ast|-ir|-S|-c] [-I DIR] [-deps] [-o PATH] file.mud";

;; 命令行解析结果（04 §8）：
;;   mode    五种前端模式之一（"-tokens"/"-ast"/"-ir"/"-S"/"-c"）或 null；
;;   deps    -deps 开关；
;;   verbose -V 调试开关；
;;   version / help  -v / -h；
;;   output  -o 的路径，没给是 null（写 stdout）；
;;   source  唯一的源文件；
;;   includes -I 的目录，按出现顺序。
let options = lmb (let mode, let deps, let verbose, let version, let help,
                   let output, let source, let includes) {
  record[ mode: mode, deps: deps, verbose: verbose, version: version,
          help: help, output: output, source: source, includes: includes ]
};

;; s 是否以 tail 结尾（04 §8：源文件必须以 .mud 结尾）。str 与 arr 都能用
;; array.len / array.slice，这里直接按字节比较。
let has_suffix = lmb (let s, let tail) {
  let n = array.len(s);
  let m = array.len(tail);
  if n < m { 0 } else { if array.slice(s, n - m, n) == tail { 1 } else { 0 } }
};

;; 是不是选项：以 '-' 开头且不是单独的 "-"（单个 "-" 按位置参数处理，
;; 与 argparse 的行为一致）。
let is_flag = lmb (let a) {
  if array.len(a) <= 1 {
    0
  } else {
    if string.find(a, "-", 0) == 0 { 1 } else { 0 }
  }
};

;; -h：用法写到 stdout，退 0（04 §8）。
let print_usage = lmb () {
  io.write(io.stdout, USAGE);
  io.write(io.stdout, "\n");
  io.exit(0)
};

;; -v：版本号写到 stdout，退 0（04 §8）。
let print_version = lmb () {
  io.write(io.stdout, string.format("nblc {}\n", [VERSION]));
  io.exit(0)
};

;; 解析命令行；用法错误直接退 2（04 §8）。返回 options 记录。
let parse_args = lmb (let argv) {
  var mode = null;
  var deps = 0;
  var verbose = 0;
  var version = 0;
  var help = 0;
  var output = null;
  var source = null;
  let includes = vec.new();
  var i = 0;
  while i < array.len(argv) {
    let a = argv[i];
    if a == "-h" or a == "--help" {
      help = 1
    } else if a == "-v" or a == "--version" {
      version = 1
    } else if a == "-V" or a == "--verbose" {
      verbose = 1
    } else if a == "-deps" {
      deps = 1
    } else if a == "-I" {
      i = i + 1;
      if i >= array.len(argv) {
        diag.usage_error("missing argument after -I")
      };
      vec.push(includes, argv[i])
    } else if a == "-o" {
      i = i + 1;
      if i >= array.len(argv) {
        diag.usage_error("missing argument after -o")
      };
      output = argv[i]
    } else if a == "-tokens" or a == "-ast" or a == "-ir" or a == "-S" or a == "-c" {
      if mode != null {
        diag.usage_error("only one of -tokens/-ast/-ir/-S/-c is allowed")
      };
      mode = a
    } else if is_flag(a) == 1 {
      diag.usage_error(string.format("unknown option: {}", [a]))
    } else {
      if source != null {
        diag.usage_error("only one source file is allowed")
      };
      source = a
    };
    i = i + 1
  };
  options(mode, deps, verbose, version, help, output, source,
          vec.to_array(includes))
};

;; 读入口文件。stage0 用 OSError 的 strerror 拼原因，语言层拿不到 errno，
;; 这里只说"读不了"（TODO：S1 时与 stage0 的诊断文本对齐）。
let read_source = lmb (let path) {
  if fs.file_exists(path) == 0 {
    diag.error(string.format("cannot read '{}'", [path]))
  };
  fs.read_file(path)
};

;; -tokens：每行 `<kind> <text> @<line>:<col>`（04 §5）。
;; token 的 file 字段是**模块显示名**（04 §1），不是命令行路径；诊断里
;; 出现的也必须是它，所以先算出来再交给 lexer。
let dump_tokens = lmb (let source) {
  let text = read_source(source);
  let display = modules.entry_module_name(source);
  let tokens = lexer.tokenize(text, display, 0);
  var i = 0;
  while i < array.len(tokens) {
    io.say(lexer.format_token(array.at(tokens, i)));
    i = i + 1
  }
};

;; -ast：与源码同形的紧凑形式，一条语句一行（04 §5）。
let dump_ast = lmb (let source) {
  let text = read_source(source);
  let display = modules.entry_module_name(source);
  let tokens = lexer.tokenize(text, display, 0);
  let module_ast = parser.parse(tokens, display);
  io.write(io.stdout, parser.format_ast(module_ast))
};

;; -deps：每行 `<路径>: <依赖>...`，依赖按出现顺序；没有依赖写 "-"（08 §6）。
let dump_deps = lmb (let source, let includes) {
  let graph = modules.scan(source, includes);
  let order = modules.resolve(graph);
  var i = 0;
  while i < array.len(order) {
    let m = array.at(order, i);
    let deps = if array.len(m.deps) == 0 { "-" } else { string.join(m.deps, ", ") };
    io.say(string.format("{}: {}", [m.display, deps]));
    i = i + 1
  }
};

;; 前端：scan → resolve → 逐模块 parse。返回 record[order, entry]；
;; 失败即中止（01 §9），不累积错误。
let run_frontend = lmb (let source, let includes) {
  let graph = modules.scan(source, includes);
  let order = modules.resolve(graph);
  var i = 0;
  while i < array.len(order) {
    let m = array.at(order, i);
    m.ast = parser.parse(m.tokens, m.display);
    diag.debug(string.format("parse: {}: ok", [m.display]));
    i = i + 1
  };
  record[ order: order, entry: graph.entry ]
};

;; 写 C 输出：给了 -o 写文件，否则写 stdout（04 §8）。
;; TODO：stage0 还会把 c_link 的 -l 列表写进 <输出>.libs，并在 -o 不以 .c
;;       结尾时给一条 warning；S1 收尾时补。
let write_c = lmb (let text, let output) {
  if output == null {
    io.write(io.stdout, text)
  } else {
    fs.write_file(output, text)
  }
};

;; -c：只跑前端，不产出任何文件，成功退 0（04 §8）。
let run_check = lmb (let source, let includes) {
  let front = run_frontend(source, includes);
  diag.debug(string.format("front-end check: ok, {} module(s)",
                           [array.len(front.order)]));
  io.exit(0)
};

;; 默认：完整流水线 scan → parse → resolve → lower → emit → 写输出。
let run_compile = lmb (let source, let includes, let output) {
  let front = run_frontend(source, includes);
  let lowered = lower.lower(front.order);
  let text = emit_c.emit(front.order, lowered);
  write_c(text, output)
};

;; 入口（08 §2.1：可达模块里唯一导出 main 的那个）。
let main = lmb () {
  let opts = parse_args(io.arguments());
  diag.set_debug(opts.verbose);
  diag.debug(string.format("nblc {} (stage1 skeleton)", [VERSION]));

  if opts.help == 1 { print_usage() };
  if opts.version == 1 { print_version() };

  ;; -S 到 S5 才定义；stage0 在 04 §8 里就是报"尚未实现"。
  if opts.mode == "-S" { diag.not_implemented("-S") };

  ;; 源文件的三种用法错误（与 stage0 的检查顺序一致）。
  if opts.source == null { diag.usage_error("missing source file") };
  if fs.file_exists(opts.source) == 0 {
    diag.usage_error(string.format("no such file: {}", [opts.source]))
  };
  if has_suffix(opts.source, ".mud") == 0 {
    diag.usage_error(string.format("{}: unknown file suffix (expected .mud)",
                                   [opts.source]))
  };

  ;; 模式分发。顺序与 stage0 一致：-tokens / -ast 先于 -deps，-deps 先于
  ;; -c 与 -ir。
  if opts.mode == "-tokens" {
    dump_tokens(opts.source)
  } else if opts.mode == "-ast" {
    dump_ast(opts.source)
  } else if opts.deps == 1 {
    dump_deps(opts.source, opts.includes)
  } else if opts.mode == "-ir" {
    diag.not_implemented("-ir (S3)")
  } else if opts.mode == "-c" {
    run_check(opts.source, opts.includes)
  } else {
    run_compile(opts.source, opts.includes, opts.output)
  }
};

export main;