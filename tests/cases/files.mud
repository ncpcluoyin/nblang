;; files.mud — std/core/fs：read_file / write_file / file_exists。
let std = import("prelude");
let fs = import("std/core/fs");
let say = std.say;
let format = std.format;
let len = std.len;

;; 测试产物放在 build/tests/ 下，属于构建目录，不进版本库。
let path = "build/tests/fs_tmp.txt";

let main = lmb () {
  fs.write_file(path, "line1\nline2\n");
  let text = fs.read_file(path);
  say(format("{} {}", [len(text), text]));
  say(fs.file_exists(path));
  say(fs.file_exists("build/tests/no_such_file.txt"))
};

export main;