;; prelude.mud — 测试用的聚合模块。
;; std 没有 `std` 聚合层（08 §1：一个模块一个文件），按模块 import；
;; 测试用例数量多，这里把常用名字聚合成一个模块，减少用例里的样板。
;;
;; 注意：format 的签名是 format(tpl, [args 数组])（02 §3.3）：
;; 语言没有变参声明（00 §3），第二个实参是数组。
let io     = import("std/core/io");
let string = import("std/core/string");
let array  = import("std/core/array");
let type   = import("std/core/type");
let fs     = import("std/core/fs");
let rec    = import("std/core/record");

let say          = io.say;
let print        = io.print;
let write        = io.write;
let write_fd     = io.write_fd;
let read_fd      = io.read_fd;
let read_byte    = io.read_byte;
let read_line    = io.read_line;
let read_all     = io.read_all;
let open         = io.open;
let close        = io.close;
let isatty       = io.isatty;
let environment  = io.environment;
let arguments    = io.arguments;
let exit         = io.exit;
let panic        = io.panic;
let stdin        = io.stdin;
let stdout       = io.stdout;
let stderr       = io.stderr;

let format       = string.format;
let join         = string.join;
let find         = string.find;
let split        = string.split;
let char_code    = string.character_code;
let character    = string.character;
let from_bytes   = string.from_bytes;
let parse_int    = string.parse_int;
let parse_float  = string.parse_float;
let to_string    = string.to_string;

let len          = array.len;
let at           = array.at;
let set_at       = array.set_at;
let filled       = array.filled;
let slice        = array.slice;
let grow         = array.grow;

let field        = rec.field;
let set_field    = rec.set_field;
let has_field    = rec.has_field;
let keys         = rec.keys;

let type_of      = type.type_of;
let to_float     = type.to_float;
let to_int       = type.to_int;

let read_file    = fs.read_file;
let write_file   = fs.write_file;
let file_exists  = fs.file_exists;

export say, print, write, write_fd, read_fd, read_byte, read_line, read_all,
       open, close, isatty, environment, arguments, exit, panic,
       stdin, stdout, stderr,
       format, join, find, split, char_code, character, parse_int,
       from_bytes, parse_float, to_string,
       len, at, set_at, filled, slice, grow,
       field, set_field, has_field, keys,
       type_of, to_float, to_int,
       read_file, write_file, file_exists;
