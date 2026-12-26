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

;; 句柄名字（02 §3.3 末尾写死的三个值）。
let stdin  = 0;
let stdout = 1;
let stderr = 2;

;; ── 便利层：读（02 §3.1）───────────────────────────────────────────────

;; 一个字节的码位；EOF 给 null。
let read_byte = lmb (let fd<int>)<int,null> {
  let chunk = read_fd(fd, 1);
  if array.len(chunk) == 0 { null } else { string.character_code(chunk) }
};

;; v4：Option<int> 版本的逐字节读；EOF 给 none()。
let read_byte_opt = lmb (let fd<int>)<Option<int>> {
  let chunk<str> = read_fd(fd, 1);
  if array.len(chunk) == 0 { option.none() } else { option.some(string.character_code(chunk)) }
};

;; 一行，不含行尾换行；EOF 且无残留给 null；末行没有换行也算一行。
;;
;; 02 §3.3 的注记说 read_line "需要跨调用保存读到一半的缓冲"，那是给
;; **按大块缓冲**的实现准备的。这里每次只 read_fd(fd, 1)，一次 read(2)
;; 恰好停在换行处，不会多读，因此不需要模块级 var，也就没有跨调用状态。
;;
;; seen 记录"读到了非换行字节"：空行（首字节就是 \n）应给 ""，而一来就
;; EOF 才给 null，两者靠 seen 与 eof 区分。行尾 \r 去掉。
let read_line = lmb (let fd<int>)<str?> {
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
      if code == 10 {          ;; '\n'
        ended = 1
      } else {
        vec.push(buf, chunk);
        seen = 1
      }
    }
  };
  ;; 去掉行尾 \r（Windows 文本行）。只剩一个 \r 时 buf 变空但 seen 仍是 1，
  ;; 所以那是"空行"而不是 EOF。
  if vec.len(buf) > 0 {
    if string.character_code(vec.get(buf, vec.len(buf) - 1)) == 13 {
      vec.pop(buf);
    }
  };
  if seen == 0 and eof == 1 { return null } else { return string.join(vec.to_array(buf), "") }
};

;; 读到 EOF 的全部字节：按块攒，最后一次 join（O(n) 而非 O(n^2)）。
let read_all = lmb (let fd<int>)<str> {
  let buf<vec<str>> = vec.new();
  var chunk<str> = read_fd(fd, 4096);
  while array.len(chunk) > 0 {
    vec.push(buf, chunk);
    chunk = read_fd(fd, 4096)
  };
  string.join(vec.to_array(buf), "")
};

;; ── 便利层：写（02 §3.1）───────────────────────────────────────────────

;; 写字符串，不追加换行。
let write = lmb (let fd<int>, let s<str>)<null> {
  write_fd(fd, s)
};

;; 先 to_string 再补一个换行。02 §3.1 的语义写作
;; `write(stdout, to_string(x)) 再补 "\n"`；这里就是两次 write，避免依赖
;; string.format 的变参形态（规范缺口见 string.mud 文件头）。
let say = lmb (let x<int,float,str,null>)<null> {
  write(stdout, string.to_string(x));
  write(stdout, "\n")
};

;; 同 say，但不补换行。
let print = lmb (let x<int,float,str,null>)<null> {
  write(stdout, string.to_string(x))
};

;; 可链式写入的流句柄（配合 `<|` 运算符，避免与普通 int 冲突）。
let Stream = record[ fd: int ];

let stream = lmb (let fd<int>)<Stream> {
  record[ fd: fd ]
};

let stdout_stream = lmb ()<Stream> {
  record[ fd: stdout ]
};

let stderr_stream = lmb ()<Stream> {
  record[ fd: stderr ]
};

export read_fd, write_fd, open, close, isatty, environment, arguments, exit,
       panic, read_byte, read_byte_opt, read_line, read_line_opt, read_all,
       write, say, print, executable_path, stdin, stdout, stderr,
       Stream, stream, stdout_stream, stderr_stream;

let read_line_opt = lmb (let fd<int>)<Option<str>> {
  let s<str?> = read_line(fd);
  if s is null { option.none() } else { option.some(s) }
};
