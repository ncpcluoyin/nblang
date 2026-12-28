;; std/core/fs.mud — 文件层便利函数（spec/02-builtins.md §3.1）
;;
;; 职责：file_exists / read_file / write_file：
;;   * file_exists 是 nb_file_exists 的薄绑定（02 §3.1 文件层表）；
;;   * read_file  = open(O_RDONLY) + read_all + close；
;;   * write_file = open(O_WRONLY|O_CREAT|O_TRUNC) + write_fd + close。
;; 依赖：std/core/io（open/close/read_all/write_fd）、runtime(nbrt)。
;; 对应规范：02 §3.1 文件层表；05 §一"模块扫描"一行用到 fs.read_file。
;;
;; ── 跨平台 flags 说明（规范缺口，报告用）────────────────────────────────
;; open 的 flags/mode 是 POSIX `open(2)` 语义（02 §3 系统表：路径、flags、
;; mode）。这里直接写 POSIX 数字：
;;     O_RDONLY                 = 0
;;     O_WRONLY | O_CREAT | O_TRUNC = 1 | 64 | 512 = 577
;;     mode 0666                = 438
;; 但 Windows CRT 的 `_open` 用完全不同的常量（_O_RDONLY=0、_O_WRONLY=1、
;; _O_CREAT=0x100、_O_TRUNC=0x200、_O_BINARY=0x8000，且缺 O_BINARY 会做
;; CRLF 转换）。因此**同一份 .mud 在 Windows 上不能直接工作**；stage0 的
;; runtime 必须在 nb_open 里做 POSIX -> CRT 的映射（并在 _WIN32 下强制
;; _O_BINARY），或者规范给 flags 定义一层语言侧常量。这里不引入 std/c，
;; 也不自己发明映射，按任务要求先把 POSIX 数字写死并注释。

let io = import("std/core/io");
let string = import("std/core/string");
let option = import("std/core/option");
let array = import("std/core/array");
let vec = import("std/core/vec");

;; 可读且存在给 1，否则 0（02 §3.1：唯一可预期失败的通道）。
;; 返回角色用 value：runtime 的 nb_file_exists 返回 NbVal。
let file_exists = c_bind_func("nb_file_exists", [value], value);

;; 整个文件：open + read_fd 循环 + close。打不开由 nb_open panic。
let read_file = lmb (let path<str>)<str> {
  let fd<int> = io.open(path, 0, 0);        ;; O_RDONLY, mode 无意义
  let buf<vec<str>> = vec.new();
  var chunk<str> = io.read_fd(fd, 4096);
  while array.len(chunk) > 0 {
    vec.push(buf, chunk);
    chunk = io.read_fd(fd, 4096)
  };
  io.close(fd);
  string.join(vec.to_array(buf), "")
};

;; 覆盖写整个文件：O_WRONLY|O_CREAT|O_TRUNC, mode 0666。
let write_file = lmb (let path<str>, let s<str>)<null> {
  let fd<int> = io.open(path, 577, 438);
  io.write_fd(fd, s);
  io.close(fd);
  null
};

export file_exists, read_file, read_file_opt, read_lines, write_file, write_lines, append_file, copy_file, remove_file, file_size, rename_file;

let read_file_opt = lmb (let path<str>)<Option<str>> {
  if file_exists(path) == 0 { option.none() } else {
    let text<str> = read_file(path);
    option.some(text)
  }
};

let append_file = lmb (let path<str>, let s<str>)<null> {
  let fd<int> = io.open(path, 1089, 438);
  io.write_fd(fd, s);
  io.close(fd);
  null
};

let copy_file = lmb (let src<str>, let dst<str>)<null> {
  let text<str> = read_file(src);
  write_file(dst, text);
  null
};

let remove_file = c_bind_func("nb_file_remove", [value], value);

let file_size = c_bind_func("nb_file_size", [value], value);

let read_lines = lmb (let path<str>)<arr<str>> {
  string.lines(read_file(path))
};

let write_lines = lmb (let path<str>, let lines<arr<str>>)<null> {
  write_file(path, string.join(lines, "\n"));
  null
};

let rename_file = c_bind_func("nb_file_rename", [value, value], value);
