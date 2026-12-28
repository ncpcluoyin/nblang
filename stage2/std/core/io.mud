;; std/core/io.mud — IO / 进程：薄绑定 + 便利层（spec/02-builtins.md §3、§3.1）
;;
;; 职责：
;;   * 薄绑定：read_fd / write_fd / open / close / isatty / environment /
;;     arguments / exit / panic，全部是 nb_* 原语；
;;   * 便利层（02 §3.1 规定必须有名字）：read_byte / read_line / read_all /
;;     write / say / print，以及句柄常量 stdin/stdout/stderr。
;; 依赖：std/core/string（to_string / format），std/core/vec（read_line/read_all
;;       攒缓冲），std/core/array（len），runtime(nbrt)。
;;       std/core 模块不写 c_link（02 §2）。
;; 对应规范：02 §3 分组表的 std/core/io 行 + §3.1 的两张读/写表。
;;
;; 注意依赖方向：io -> string、io -> vec、io -> array；string / vec 都**不**
;; import io（它们各自私有绑定 nb_panic，02 §3.0 允许），因此不存在 08 §9
;; 禁止的循环依赖。

let string = import("std/core/string");
let vec    = import("std/core/vec");
let array  = import("std/core/array");
let option = import("std/core/option");

;; ── 薄绑定（02 §3 系统表）────────────────────────────────────────────────
let read_fd     = c_bind_func("nb_read_fd",     [value, value], value);
let write_fd    = c_bind_func("nb_write_fd",    [value, value], none);
let open        = c_bind_func("nb_open",        [value, value, value], int);
let close       = c_bind_func("nb_close",       [value], none);
let isatty      = c_bind_func("nb_isatty",      [value], value);
let environment = c_bind_func("nb_environment", [value], value);
let arguments   = c_bind_func("nb_arguments",   [], value);
let executable_path = c_bind_func("nb_executable_path", [], value);
let exit        = c_bind_func("nb_exit",        [value], none);
let panic       = c_bind_func("nb_panic",       [value], none);

;; 句柄常量（底层薄绑定 write_fd/read_fd 使用）。
let STDIN_FD  = 0;
let STDOUT_FD = 1;
let STDERR_FD = 2;

;; Sink / Source trait（与 std/core/sink、std/core/source 约定一致）。
;; 注：流在概念上同时实现了读（Source<str>）与写（Sink<str>）；实际单向流
;;（如只读 stdin、只写 stdout/stderr）允许将另一方向的方法保持悬空（do-nothing / 返回空或 none）。
let Sink<Item> = trait[
  push: fn(Self, Item) -> Self,
];

let Source<Item> = trait[
  next: fn(Self) -> Option<Item>,
];

let __stream_read_line_fd = lmb (let fd<int>)<str?> {
  let buf<vec<str>> = vec.new();
  var ended = 0;
  var eof = 0;
  var seen = 0;
  while ended == 0 and eof == 0 {
    let chunk<str> = read_fd(fd, 1);
    if array.len(chunk) == 0 {
      eof = 1
    } else {
      let code = string.character_code(chunk);
      if code == 10 {
        ended = 1
      } else {
        vec.push(buf, chunk);
        seen = 1
      }
    }
  };
  if vec.len(buf) > 0 {
    if string.character_code(vec.get(buf, vec.len(buf) - 1)) == 13 {
      vec.pop(buf);
    }
  };
  if seen == 0 and eof == 1 { return null } else { return string.join(vec.to_array(buf), "") }
};

;; 可链式写入 / 读取的流对象（纯 record + trait + impl）。
let Stream<type> = record[
  fd: int,

  ;; 固有方法：支持 `xxx |> io.stdout.write`、`io.stdin.read() |> ...`、`s.read_line()`
  write: lmb (self, s<str>)<Stream> {
    write_fd(self.fd, s);
    self
  },
  read: lmb (self)<str> {
    let buf<vec<str>> = vec.new();
    var chunk<str> = read_fd(self.fd, 4096);
    while array.len(chunk) > 0 {
      vec.push(buf, chunk);
      chunk = read_fd(self.fd, 4096)
    };
    string.join(vec.to_array(buf), "")
  },
  read_line: lmb (self)<str?> {
    __stream_read_line_fd(self.fd)
  },

  Sink<str>: impl[
    push: lmb (self, s<str>)<Stream> {
      write_fd(self.fd, s);
      self
    },
  ],
  Source<str>: impl[
    next: lmb (self)<Option<str>> {
      let line<str?> = __stream_read_line_fd(self.fd);
      if line is null { option.none() } else { option.some(line) }
    },
  ],
];

let stream = lmb (let fd<int>)<Stream> {
  record[ fd: fd ]
};

let stdin<Stream>  = record[ fd: STDIN_FD ];
let stdout<Stream> = record[ fd: STDOUT_FD ];
let stderr<Stream> = record[ fd: STDERR_FD ];

;; ── 便利层：读（02 §3.1）───────────────────────────────────────────────

;; 一个字节的码位；EOF 给 null。
let read_byte = lmb (let s<Stream>)<int,null> {
  let chunk = read_fd(s.fd, 1);
  if array.len(chunk) == 0 { null } else { string.character_code(chunk) }
};

;; v4：Option<int> 版本的逐字节读；EOF 给 none()。
let read_byte_opt = lmb (let s<Stream>)<Option<int>> {
  let chunk<str> = read_fd(s.fd, 1);
  if array.len(chunk) == 0 { option.none() } else { option.some(string.character_code(chunk)) }
};

;; 一行，不含行尾换行；EOF 且无残留给 null；末行没有换行也算一行。
let read_line = lmb (let s<Stream>)<str?> {
  let buf<vec<str>> = vec.new();
  var ended = 0;
  var eof = 0;
  var seen = 0;
  while ended == 0 and eof == 0 {
    let chunk<str> = read_fd(s.fd, 1);
    if array.len(chunk) == 0 {
      eof = 1
    } else {
      let code = string.character_code(chunk);
      if code == 10 {          ;; '\n'
        ended = 1
      } else {
        vec.push(buf, chunk);
        seen = 1
      }
    }
  };
  if vec.len(buf) > 0 {
    if string.character_code(vec.get(buf, vec.len(buf) - 1)) == 13 {
      vec.pop(buf);
    }
  };
  if seen == 0 and eof == 1 { return null } else { return string.join(vec.to_array(buf), "") }
};

;; 读到 EOF 的全部字节：按块攒，最后一次 join（O(n) 而非 O(n^2)）。
let read_all = lmb (let s<Stream>)<str> {
  let buf<vec<str>> = vec.new();
  var chunk<str> = read_fd(s.fd, 4096);
  while array.len(chunk) > 0 {
    vec.push(buf, chunk);
    chunk = read_fd(s.fd, 4096)
  };
  string.join(vec.to_array(buf), "")
};

;; ── 便利层：写（02 §3.1）───────────────────────────────────────────────

;; 写字符串，不追加换行。
let write = lmb (let s<Stream>, let text<str>)<null> {
  write_fd(s.fd, text)
};

;; 先 to_string 再补一个换行。
let say = lmb (let x<int,float,str,null>)<null> {
  write(stdout, string.to_string(x));
  write(stdout, "\n")
};

;; 同 say，但不补换行。
let print = lmb (let x<int,float,str,null>)<null> {
  write(stdout, string.to_string(x))
};

let stdout_stream = lmb ()<Stream> { stdout };
let stderr_stream = lmb ()<Stream> { stderr };

export read_fd, write_fd, open, close, isatty, environment, arguments, exit,
       panic, read_byte, read_byte_opt, read_line, read_line_opt, read_all,
       write, say, print, executable_path,
       STDIN_FD, STDOUT_FD, STDERR_FD, stdin, stdout, stderr,
       Stream, stream, stdout_stream, stderr_stream, Sink, Source;

let read_line_opt = lmb (let s<Stream>)<Option<str>> {
  let line<str?> = read_line(s);
  if line is null { option.none() } else { option.some(line) }
};
