;; stage2/nbir.mud — NBIR v1 → AT&T x86-64 汇编后端（CLI + 文件句柄框架）
;;
;; 用法：
;;   nbir [options] <input.ir>
;;   nbir [options] -                (从 stdin 读入 NBIR)
;;
;; 选项：
;;   -o <path> / --output=<path>     输出汇编文件路径（省略则写 stdout）
;;   --abi=<win64|sysv64>            目标 ABI（默认 win64）
;;   -h / --help                     显示帮助

import [
  "std/core/io",
  "std/core/fs",
  "std/core/array",
  "std/core/string",
];

let Options<type> = record[
  input: str,
  output: str,
  abi: str,
  help: int,
];

let print_usage = lmb ()<null> {
  io.stdout <| "usage: nbir [-o PATH | --output=PATH] [--abi=win64|sysv64] [-h] <input.ir | ->\n";
  null
};

let parse_args = lmb (let argv<arr<str>>)<Options> {
  var input = "";
  var output = "";
  var abi = "win64";
  var help = 0;

  let n = array.len(argv);
  var i = 0;
  while i < n {
    let a = array.at(argv, i);
    if a == "-h" or a == "--help" {
      help = 1
    } else if a == "-o" {
      if i + 1 >= n {
        io.stderr <| "nbir: error: -o requires a path\n";
        io.exit(2)
      };
      i = i + 1;
      output = array.at(argv, i)
    } else if string.starts_with(a, "--output=") == 1 {
      output = string.slice(a, 9, array.len(a))
    } else if string.starts_with(a, "--abi=") == 1 {
      abi = string.slice(a, 6, array.len(a))
    } else if a != "-" and string.starts_with(a, "-") == 1 {
      io.stderr <| string.format("nbir: error: unknown option '{}'\n", [a]);
      io.exit(2)
    } else {
      if input != "" {
        io.stderr <| string.format("nbir: error: unexpected extra input '{}'\n", [a]);
        io.exit(2)
      };
      input = a
    };
    i = i + 1
  };

  if abi != "win64" and abi != "sysv64" {
    io.stderr <| string.format("nbir: error: unsupported abi '{}' (expected win64 or sysv64)\n", [abi]);
    io.exit(2)
  };

  record[ input: input, output: output, abi: abi, help: help ]
};

;; 打开输入流句柄：
;;   - input 为 "" 或 "-" → 返回 io.stdin（is_file = 0，无需 close）
;;   - 否则校验文件存在并以 O_RDONLY (0) 打开，包装为 Stream（is_file = 1）
let open_input = lmb (let path<str>)<record[stream: record[fd: int], is_file: int]> {
  if path == "" or path == "-" {
    return record[ stream: io.stdin, is_file: 0 ]
  };
  if fs.file_exists(path) == 0 {
    io.stderr <| string.format("nbir: error: no such file: {}\n", [path]);
    io.exit(1)
  };
  let fd<int> = io.open(path, 0, 0);
  record[ stream: io.stream(fd), is_file: 1 ]
};

;; 打开输出流句柄：
;;   - path 为 "" → 返回 io.stdout（is_file = 0）
;;   - 否则以 O_WRONLY|O_CREAT|O_TRUNC (577), mode 0666 (438) 打开
let open_output = lmb (let path<str>)<record[stream: record[fd: int], is_file: int]> {
  if path == "" {
    return record[ stream: io.stdout, is_file: 0 ]
  };
  let fd<int> = io.open(path, 577, 438);
  record[ stream: io.stream(fd), is_file: 1 ]
};

let main = lmb ()<int> {
  let argv<arr<str>> = io.arguments();
  let opts = parse_args(argv);
  if opts.help == 1 {
    print_usage();
    return 0
  };

  if opts.input == "" {
    print_usage();
    return 2
  };
  let inp = open_input(opts.input);
  defer {
    if inp.is_file == 1 { io.close(inp.stream.fd) }
  };

  let out = open_output(opts.output);
  defer {
    if out.is_file == 1 { io.close(out.stream.fd) }
  };

  ;; TODO: 在此处消费 inp.stream（可用 `io.read_line(inp.stream)` / `io.read_all(inp.stream)`）
  ;;       并将生成的 AT&T 汇编写入 out.stream（`io.write(out.stream, "...")`）
  var line_count = 0;
  var line<str?> = io.read_line(inp.stream);
  while line is not null {
    line_count = line_count + 1;
    line = io.read_line(inp.stream)
  };
  io.stderr <| string.format("nbir: read {} line(s) (abi={})\n", [line_count, opts.abi]);
  0
};

export main;
