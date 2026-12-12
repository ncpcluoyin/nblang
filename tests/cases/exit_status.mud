;; exit_status.mud — exit 决定进程退出码（正常结束是 0）。
let std = import("prelude");
let say = std.say;
let exit = std.exit;

let main = lmb () {
  say("before exit");
  exit(3)
};

export main;