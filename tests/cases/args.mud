;; args.mud — arguments() 不含程序名，按顺序返回 str 数组。
let std = import("prelude");
let say = std.say;
let format = std.format;
let arguments = std.arguments;
let len = std.len;
let join = std.join;

let main = lmb () {
  let args = arguments();
  say(len(args));
  say(join(args, "|"))
};

export main;