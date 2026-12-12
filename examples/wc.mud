;; wc.mud — 数行数、词数、字节数。
;; 用法：build/wc.exe README.md [文件...]；不给文件时读 stdin（06 §1 的 read_all）。
let io = import("std/core/io");
let fs = import("std/core/fs");
let string = import("std/core/string");
let array = import("std/core/array");
let say = io.say;
let format = string.format;
let len = array.len;
let at = array.at;

;; 数一段文本的 <行数> <词数> <字节数> <名字>。
let count = lmb (let name, let text) {
  let size = len(text);
  var lines = 0;
  var words = 0;
  var in_word = 0;
  var i = 0;
  while i < size {
    let code = at(text, i);
    if code == 10 { lines = lines + 1 };
    if code == 32 or code == 9 or code == 10 or code == 13 {
      in_word = 0
    } else {
      if in_word == 0 {
        words = words + 1;
        in_word = 1
      }
    };
    i = i + 1
  };
  say(format("{} {} {} {}", [lines, words, size, name]))
};

let main = lmb () {
  let args = io.arguments();
  if len(args) == 0 {
    count("-", io.read_all(io.stdin))
  } else {
    var i = 0;
    while i < len(args) {
      count(args[i], fs.read_file(args[i]));
      i = i + 1
    }
  }
};

export main;