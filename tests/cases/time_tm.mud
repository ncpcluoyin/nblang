;; time_tm.mud — std/c/time 的 struct tm 通道：tm_alloc / mktime / tm_* /
;; localtime / gmtime / time(null)。
;;
;; 只断言确定性部分：2026-12-13 是星期日（wday=0），2026 年不是闰年
;; （yday=346，0 起）。壁钟值本身不打印，只检查它落在合理范围。
let std = import("prelude");
let time = import("std/c/time");
let say = std.say;
let format = std.format;

let main = lmb () {
  ;; 造一个 2026-12-13 00:00:00 的 struct tm，再让 mktime 归一化。
  let t = time.tm_alloc();
  time.tm_set_year(t, 126);        ;; 年份从 1900 起
  time.tm_set_mon(t, 11);          ;; 月份从 0 起
  time.tm_set_mday(t, 13);
  time.tm_set_hour(t, 0);
  time.tm_set_min(t, 0);
  time.tm_set_sec(t, 0);
  time.tm_set_isdst(t, -1);

  let stamp = time.mktime(t);
  if stamp == -1 {
    std.panic("mktime failed")
  };
  say(format("date {} {} {}", [time.tm_year(t) + 1900, time.tm_mon(t) + 1,
                               time.tm_mday(t)]));
  say(format("wday {} yday {}", [time.tm_wday(t), time.tm_yday(t)]));
  ;; strftime 走 out_buf + cstr + bytes：容量是值，长度取 C 返回值。
  say(time.strftime(64, "%Y-%m-%d", t));

  ;; 壁钟：time(null) -> localtime / gmtime -> 读字段
  let now = time.time(null);
  let local = time.localtime(now);
  let utc = time.gmtime(now);
  if time.tm_year(local) < 100 or time.tm_year(utc) < 100 {
    std.panic("year looks wrong")
  };
  say("time_tm ok")
};

export main;
