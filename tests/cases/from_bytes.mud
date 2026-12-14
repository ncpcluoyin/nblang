;; from_bytes.mud — arr -> str（at(str, i) 的逆运算，02 §3.3 v3.35）：
;; 半开区间、含 NUL 不截断、UTF-8 逐字节搬、结果是一次拷贝。
let std = import("prelude");
let say = std.say;
let format = std.format;
let len = std.len;
let at = std.at;
let set_at = std.set_at;
let filled = std.filled;
let from_bytes = std.from_bytes;

let main = lmb () {
  ;; 半开区间：整段 / 子段 / 空段 / 空数组
  say(from_bytes([65, 66, 67], 0, 3));
  say(from_bytes([65, 66, 67], 1, 2));
  say(format("empty={}", [len(from_bytes([65, 66, 67], 1, 1))]));
  say(format("empty-arr={}", [len(from_bytes([], 0, 0))]));
  ;; 含 NUL 不截断：str 的长度是字节数，不是 C 字符串
  let nul = from_bytes([0, 65], 0, 2);
  say(format("nul len={} [{}] [{}]", [len(nul), at(nul, 0), at(nul, 1)]));
  ;; UTF-8 多字节：from_bytes 不校验编码，逐字节搬
  let zh = from_bytes([230, 177, 137], 0, 3);
  say(format("utf8 len={} {} {} {}",
             [len(zh), at(zh, 0), at(zh, 1), at(zh, 2)]));
  ;; 结果拷贝：改源数组不影响已建好的 str（02 §3.3 v3.35 用例 13）
  let bytes = [65];
  let s = from_bytes(bytes, 0, 1);
  set_at(bytes, 0, 66);
  say(format("copy [{}] src={}", [s, at(bytes, 0)]));
  ;; 往返 1：单字节 -> str -> at 回来，0..255 全等
  let samples = [0, 1, 65, 127, 128, 255];
  var same = 1;
  for let b in samples {
    if at(from_bytes([b], 0, 1), 0) != b { same = 0 }
  };
  say(format("roundtrip-1byte={}", [same]));
  ;; 往返 2：任意 str -> 逐字节数组 -> from_bytes 等于原串
  let text = "nblang 中文 from_bytes";
  let acc = filled(len(text), 0);
  var i = 0;
  for let b in text {
    set_at(acc, i, b);
    i = i + 1
  };
  say(format("roundtrip-str={}", [from_bytes(acc, 0, len(acc)) == text]))
};

export main;