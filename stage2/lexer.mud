;; stage1/lexer.mud — 词法分析（spec/04-interfaces.md §1、§5）
;;
;; 输入是整个文件的字节（nblang 的 str 就是字节串；标识符只允许 ASCII，多字节
;; 字符只出现在字符串与注释里，所以按字节切不会切坏 UTF-8）。输出 token 数组，
;; 最后一个是 EOF。
;;
;; Token 形状（04 §1，用 record 表达）：
;;     record[ kind: "INT", file_id: 0, line: 1, col: 1, text: "42",
;;             value: 42, big: 0 ]
;; * kind：下面七个常量之一，与 stage0 打印的 kind 名字相同；
;; * file_id：文件表下标，0 = 入口文件（04 §1 要求从第一天就有）；
;; * line / col：1 起，col 以字节计；
;; * text：词素原文（含字符串引号、数字的原始写法）；
;; * value：INT/FLOAT 解析后的数值，STR 解码转义后的串，其余 null；
;; * big：**stage1 内部字段**，见下面「整数越界怎么表示」。
;; 04 §1 里的 loc/len 是指向源码缓冲的 C 指针；nblang 的 str 自带长度，这里
;; 直接存 text，偏移由切片算，不需要额外字段。
;;
;; ── 整数越界怎么表示（stage1 特有）──────────────────────────────────────
;; stage0 用 Python 的任意精度 int 收数字，越界留到 parser 的
;; `_check_int_literals` 再报（位置是字面量所在 token）。nblang 的 int 是
;; 64 位、溢出回绕，所以"9223372036854775808" 这种值没法原样存进 value。
;; 但有一个值必须活下来：`-9223372036854775808` 合法（01 §7.1，一元减号
;; 把 2^63 折成 INT_MIN），词法阶段不能提前报错。于是 token 多带一个 big：
;;     0 = 正常（|值| ≤ INT64_MAX）
;;     1 = 值正好是 2^63（可以且只可以被一元减号折成 INT_MIN）
;;     2 = 值已超出 2^63（无论后面有没有负号都越界）
;; parser 只对 big ∈ {1,2} 的 Int 节点在解析结束后报
;; `integer literal out of range`；big=1 若被一元减号折掉就降回 0。
;; 这样 -tokens 仍能照常打印原文，报错时机也与 stage0 对齐（不是词法错误）。
;;
;; 依赖：stage1/diag、std/core/{string,array,vec}。依赖方向：lexer 在最底层
;; （03 §5），不 import 其它阶段。

let diag   = import("diag");
let string = import("std/core/string");
let array  = import("std/core/array");
let vec    = import("std/core/vec");

;; 04 §1 的 TokenKind。存名字而不是整数：-tokens 快照直接打印 kind，
;; 名字与 stage0 一致最省事（stage0 的 Token.kind 就是 "INT" 这类字符串）。
let TK_INT   = 0;
let TK_FLOAT = 1;
let TK_STR   = 2;
let TK_IDENT = 3;
let TK_OP    = 4;
let TK_PUNCT = 5;
let TK_EOF   = 6;

;; 64 位整数边界（01 §7.1）。INT_MIN 写成 `-最大值 - 1`：字面量
;; `-9223372036854775808` 走的是"一元减号折 2^63"，在 stage1 自己的词法里
;; 也要经过 big=1 那条路，写在这里反而更绕。
let INT_MAX = 9223372036854775807;
let INT_MIN = -9223372036854775807 - 1;

;; 浮点字面量的上界（binary64 最大有限值，01 §7.2）。超出就是编译错误。
let FLOAT_MAX = 1.7976931348623157e308;

;; 2^63 / 16 与 2^63 / 10 的向下取整，供十进制/十六进制累积时判越界用。
let HEX_PIVOT   = 576460752303423488;
let DEC_PIVOT   = 922337203685477580;

;; 构造一个 token；字段与上面注释的顺序一致。
let token = lmb (let kind<int>, let file_id<int>, let line<int>, let col<int>,
                 let text<str>)
  <record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
  record[ kind: kind, file_id: file_id, line: line, col: col,
          text: text, ival: 0, fval: 0.0, sval: "", big: 0 ]
};

;; 两位小写十六进制（不带 0x 前缀），给 escape_bytes 与错误消息共用。
let __hex2 = lmb (let value<int>)<str> {
  let digits = "0123456789abcdef";
  let hi = (value >> 4) & 15;
  let lo = value & 15;
  string.format("{}{}", [string.slice(digits, hi, hi + 1),
                         string.slice(digits, lo, lo + 1)])
};

;; -tokens 的词素写法（04 §5.1、§5.2）：
;;   * STR 打印**解码后**的字节串，按 §5.1 转义（stage0 就是这么做的：
;;     它用 parser.escape_bytes(tok.value)，不是原文）；
;;   * 其余 kind 原样打印词素。
let escape_bytes = lmb (let data<str>)<str> {
  let n = array.len(data);
  let parts = array.filled(n + 2, "");
  array.set_at(parts, 0, "\"");
  var i = 0;
  while i < n {
    let b = array.at(data, i);
    var piece = "";
    if b == 34 {
      piece = "\\\""
    } else if b == 92 {
      piece = "\\\\"
    } else if b == 10 {
      piece = "\\n"
    } else if b == 9 {
      piece = "\\t"
    } else if b == 0 {
      piece = "\\0"
    } else if b >= 32 and b <= 126 {
      ;; 可打印 ASCII 原样输出。注意这里只覆盖 0x20..0x7E：高位字节
      ;; （UTF-8 的续字节）一律落到下面的 \xNN，与 stage0 一致。
      piece = string.character(b)
    } else {
      piece = string.format("\\x{}", [__hex2(b)])
    };
    array.set_at(parts, i + 1, piece);
    i = i + 1
  };
  array.set_at(parts, n + 1, "\"");
  string.join(parts, "")
};

;; -tokens 的一行（04 §5）：`<kind> <text> @<line>:<col>`。
let format_token = lmb (let tok<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>)
  <str> {
  let text = if tok.kind == TK_STR { escape_bytes(tok.sval) } else { tok.text };
  string.format("{} {} @{}:{}", [__kind_name(tok.kind), text, tok.line, tok.col])
};

;; 把字节值写成 UTF-8 文本：<0x80 一字节，其余按两字节序列。
;; 只为对齐 stage0 的错误消息——Python 的 `chr(b)` 会把它当码位再编码成
;; UTF-8，所以 `\<0xC8>` 在 stderr 里是 `\` 加两个字节 0xC3 0x88。
let __utf8_char = lmb (let c<int>)<str> {
  if c < 128 {
    string.character(c)
  } else {
    string.format("{}{}", [string.character(192 + (c >> 6)),
                           string.character(128 + (c & 63))])
  }
};

;; 词法入口（04 §3）。text 是整个文件，file 是显示路径（报错用），
;; file_id 是文件表下标。返回 token 数组，含末尾 EOF。
;;
;; 实现方式：状态（pos / line / line_start）是 tokenize 的局部 var，各辅助
;; 闭包捕获它们（01 §3.3：捕获是引用，赋值可见）。这相当于 stage0 的
;; Lexer 对象，只是没有类语法可用。
let tokenize = lmb (let text<str>, let file<str>, let file_id<int>)
  <arr<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>> {
  let n<int> = array.len(text);

  ;; ── 扫描状态 ──────────────────────────────────────────────────────────
  var pos<int> = 0;           ;; 当前字节下标
  var line<int> = 1;          ;; 当前行号（1 起）
  var line_start<int> = 0;    ;; 当前行首的字节下标（算列号用）
  let tokens<vec<record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]>> = vec.new();

  ;; 某个字节下标对应的列号（1 起，按字节）。
  let col_of = lmb (let at<int>)<int> {
    at - line_start + 1
  };

  ;; 取字节；越界给 -1。用 -1 而不是 null，是因为调用方全是整数比较
  ;; （`c >= 48 and c <= 57` 这种），null 参与比较会 panic。
  let byte_at = lmb (let at<int>)<int> {
    if at < 0 or at >= n { -1 } else { array.at(text, at) }
  };

  ;; 看当前/后面的字节；offset 可正可负，越界给 -1。
  let peek = lmb (let offset<int>)<int> {
    byte_at(pos + offset)
  };

  ;; 前进 count 个字节，途中维护行号与行首位置（对应 stage0 的 _advance）。
  let advance = lmb (let count<int>)<null> {
    var k<int> = 0;
    while k < count and pos < n {
      if array.at(text, pos) == 10 {      ;; '\n'
        line = line + 1;
        line_start = pos + 1
      };
      pos = pos + 1;
      k = k + 1
    }
  };

  ;; 收一个 token：[start, end) 的原文 + 解析后的值。
  ;; 行号取"当前行"（与 stage0 的 _line_at 相同），列号用当前行首换算；
  ;; 所有 token 都不跨行（字符串里不许裸换行），两者等价。
  let add_plain = lmb (let kind<int>, let start<int>, let end<int>)
    <record[kind:int, file_id:int, line:int, col:int, text:str, ival:int, fval:float, sval:str, big:int]> {
    let t = token(kind, file_id, line, col_of(start),
                  string.slice(text, start, end));
    vec.push(tokens, t);
    t
  };
  let add_int = lmb (let kind<int>, let start<int>, let end<int>, let value<int>, let big<int>)<null> {
    let t = token(kind, file_id, line, col_of(start),
                  string.slice(text, start, end));
    t.ival = value;
    t.big = big;
    vec.push(tokens, t)
  };
  let add_float = lmb (let kind<int>, let start<int>, let end<int>, let value<float>)<null> {
    let t = token(kind, file_id, line, col_of(start),
                  string.slice(text, start, end));
    t.fval = value;
    vec.push(tokens, t)
  };
  let add_str = lmb (let kind<int>, let start<int>, let end<int>, let value<str>)<null> {
    let t = token(kind, file_id, line, col_of(start),
                  string.slice(text, start, end));
    t.sval = value;
    vec.push(tokens, t)
  };

  ;; [at, at+len(lit)) 是否等于 lit（对应 bytes.startswith）。
  let starts_with = lmb (let at<int>, let lit<str>)<int> {
    let m = array.len(lit);
    if at < 0 or at + m > n {
      0
    } else {
      if string.slice(text, at, at + m) == lit { 1 } else { 0 }
    }
  };

  ;; ── 字节分类 ──────────────────────────────────────────────────────────
  ;; 全部按字节值比较；不依赖 locale，也不受 UTF-8 影响。
  let is_digit = lmb (let c<int>)<int> { c >= 48 and c <= 57 };
  let is_hex = lmb (let c<int>)<int> {
    (c >= 48 and c <= 57) or (c >= 97 and c <= 102) or (c >= 65 and c <= 70)
  };
  let is_ident_start = lmb (let c<int>)<int> {
    (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95
  };
  let is_ident_cont = lmb (let c<int>)<int> {
    is_ident_start(c) or is_digit(c)
  };
  let is_space = lmb (let c<int>)<int> {
    c == 32 or c == 9 or c == 13 or c == 10
  };
  let hex_value = lmb (let c<int>)<int> {
    if c >= 48 and c <= 57 { return c - 48 };
    if c >= 97 and c <= 102 { return c - 97 + 10 };
    c - 65 + 10
  };

  ;; 单字节符号的 kind："OP" / "PUNCT" / ""（空串 = 不是符号）。
  let symbol_kind = lmb (let c<int>)<int> {
    if c == 43 or c == 45 or c == 42 or c == 47 or c == 37
       or c == 38 or c == 124 or c == 94 or c == 126
       or c == 60 or c == 62 or c == 61 {
      return TK_OP
    };
    if c == 40 or c == 41 or c == 91 or c == 93 or c == 123 or c == 125
       or c == 44 or c == 59 or c == 46 or c == 58 or c == 33 or c == 63 {
      return TK_PUNCT
    };
    -1
  };

  ;; 尝试匹配一个运算符/标点，成功返回 1。最长匹配优先：
  ;; 先试两字节（`<<` `>>` `<=` `>=` `==` `!=` `->`），再试单字节。
  ;; 顺序是硬要求：`->` 必须先于 `-`，否则 `0 -> x` 会被切成 `-` 和 `>`。
  let match_symbol = lmb ()<int> {
    if pos + 1 < n {
      let two = string.slice(text, pos, pos + 2);
      if two == "<<" or two == ">>" or two == "<=" or two == ">="
         or two == "==" or two == "!=" {
        let start = pos;
        advance(2);
        add_plain(TK_OP, start, pos);
        return 1
      };
      if two == "->" {
        let start = pos;
        advance(2);
        add_plain(TK_PUNCT, start, pos);
        return 1
      }
    };
    let kind = symbol_kind(peek(0));
    if kind < 0 { return 0 };
    let start = pos;
    advance(1);
    add_plain(kind, start, pos);
    1
  };

  ;; ── 标识符 ────────────────────────────────────────────────────────────
  ;; 字母或 `_` 开头，后续字母/数字/`_`。关键字不在这里分流：
  ;; 它同样是 IDENT，是否为关键字由 parser 查表决定（04 §1）。
  let lex_ident = lmb ()<null> {
    let start = pos;
    advance(1);
    while is_ident_cont(peek(0)) { advance(1) };
    add_plain(TK_IDENT, start, pos); null
  };

  ;; ── 数字 ──────────────────────────────────────────────────────────────
  ;; INT   : `[0-9]+` 或 `0x` 十六进制
  ;; FLOAT : `[0-9]+ '.' [0-9]+`，指数部分可选（00 §1）
  ;; 小数点后至少一位，所以 `1.` 是词法错误；`1e10` 因为缺小数点会被切成
  ;; INT("1") + IDENT("e10")，由 parser 报语法错（stage0 同样处理）。
  ;; 越界不在这里报：big 记状态，parser 统一报（见文件头）。
  let lex_number = lmb ()<int> {
    let start<int> = pos;
    let start_line<int> = line;
    let start_col<int> = col_of(start);

    ;; 十六进制整数：0x 后必须至少一个 hex 位。
    if peek(0) == 48 and (peek(1) == 120 or peek(1) == 88) {
      advance(2);
      let digits_start<int> = pos;
      var hex_value_so_far<int> = 0;
      var big<int> = 0;
      while is_hex(peek(0)) {
        let d = hex_value(peek(0));
        if big != 0 {
          ;; 已经是 2^63 或更大，再来一位只会更大。
          big = 2
        } else if hex_value_so_far > HEX_PIVOT {
          big = 2
        } else if hex_value_so_far == HEX_PIVOT {
          if d > 8 {
            big = 2
          } else if d == 8 {
            ;; 正好是 2^63：先存成回绕后的 INT_MIN，parser 决定折不折。
            big = 1;
            hex_value_so_far = INT_MIN
          } else {
            hex_value_so_far = hex_value_so_far * 16 + d
          }
        } else {
          hex_value_so_far = hex_value_so_far * 16 + d
        };
        advance(1)
      };
      if pos == digits_start {
        diag.error_at(file, line, col_of(pos),
                      "hex literal needs at least one digit")
      };
      add_int(TK_INT, start, pos, hex_value_so_far, big);
      return 0
    };

    ;; 十进制整数部分。
    var value<int> = 0;
    var big<int> = 0;
    while is_digit(peek(0)) {
      let d = peek(0) - 48;
      if big != 0 {
        big = 2
      } else if value > DEC_PIVOT {
        big = 2
      } else if value == DEC_PIVOT {
        if d > 8 {
          big = 2
        } else if d == 8 {
          ;; 正好 2^63（9223372036854775808）。
          big = 1;
          value = INT_MIN
        } else {
          value = value * 10 + d
        }
      } else {
        value = value * 10 + d
      };
      advance(1)
    };

    ;; 小数点：必须后面还有数字，否则是词法错误（`1.` / `1.foo`）。
    ;; 遇到 `..`（区间迭代 `0..10`）时不要按小数点吞掉。
    if peek(0) == 46 and peek(1) != 46 {
      if peek(1) < 48 or peek(1) > 57 {
        diag.error_at(file, line, col_of(pos),
                      "float literal needs a digit after '.'")
      };
      advance(1);
      while is_digit(peek(0)) { advance(1) };

      ;; 指数：e/E [+-]? digits，指数数字必须存在。数字不存在时把位置
      ;; 退回 'e'，报错列号与 stage0 一致。
      if peek(0) == 101 or peek(0) == 69 {
        let save = pos;
        advance(1);
        if peek(0) == 43 or peek(0) == 45 { advance(1) };
        if peek(0) < 48 or peek(0) > 57 {
          pos = save;
          diag.error_at(file, line, col_of(pos),
                        "exponent needs at least one digit")
        };
        while is_digit(peek(0)) { advance(1) }
      };
      let raw = string.slice(text, start, pos);
      let number = string.parse_float(raw);
      ;; 01 §7.2（v3.32）：浮点字面量超出 binary64 范围是编译错误。
      ;; 文法里没有 "nan"/"inf" 拼写，strtod 只会因溢出给 ±inf，所以
      ;; 与 DBL_MAX 比一次就够。
      if number > FLOAT_MAX or number < 0.0 - FLOAT_MAX {
        diag.error_at(file, start_line, start_col,
                      "float literal out of range")
      };
      add_float(TK_FLOAT, start, pos, number);
      return 0
    };

    add_int(TK_INT, start, pos, value, big);
    0
  };

  ;; ── 字符串 ────────────────────────────────────────────────────────────
  ;; 转义仅 `\" \\ \n \t \0 \xNN`（00 §1）。value 存**解码后**的字节；
  ;; 未终止、非法转义、坏 `\xNN` 都是词法错误。
  let lex_string = lmb ()<null> {
    let start = pos;
    advance(1);                     ;; 开头的引号
    let out<vec<str>> = vec.new();
    var done<int> = 0;
    while done == 0 {
      if pos >= n {
        diag.error_at(file, line, col_of(start),
                      "unterminated string literal")
      };
      let c = peek(0);
      if c == 10 {
        ;; 字符串里不许裸换行：报错位置在**开引号**处。
        diag.error_at(file, line, col_of(start),
                      "unterminated string literal")
      };
      if c == 34 {
        advance(1);
        done = 1
      } else if c != 92 {
        vec.push(out, string.character(c));
        advance(1)
      } else {
        ;; 反斜杠转义。位置记在反斜杠上（与 stage0 一致）。
        let esc_line = line;
        let esc_col = col_of(pos);
        advance(1);                 ;; '\'
        if pos >= n {
          diag.error_at(file, line, col_of(start),
                        "unterminated string literal")
        };
        let e = peek(0);
        if e == 34 or e == 92 {     ;; \"  \\
          vec.push(out, string.character(e));
          advance(1)
        } else if e == 110 {        ;; \n
          vec.push(out, string.character(10));
          advance(1)
        } else if e == 116 {        ;; \t
          vec.push(out, string.character(9));
          advance(1)
        } else if e == 48 {         ;; \0
          vec.push(out, string.character(0));
          advance(1)
        } else if e == 120 {        ;; \xNN
          advance(1);
          if pos + 2 > n or is_hex(peek(0)) == 0 or is_hex(peek(1)) == 0 {
            diag.error_at(file, esc_line, esc_col,
                          "\\x escape needs exactly two hex digits")
          };
          let hi = hex_value(peek(0));
          let lo = hex_value(peek(1));
          vec.push(out, string.character(hi * 16 + lo));
          advance(2)
        } else {
          diag.error_at(file, esc_line, esc_col,
                        string.format("unknown escape sequence \\{}",
                                      [__utf8_char(e)]))
        }
      }
    };
    add_str(TK_STR, start, pos, string.join(vec.to_array(out), ""))
  };

  ;; ── 主循环 ────────────────────────────────────────────────────────────
  while pos < n {
    let c = peek(0);
    if is_space(c) {
      ;; 1) 空白（含 \r）：换行只影响行号，不是 token。
      advance(1)
    } else if c == 59 and peek(1) == 59 {
      ;; 2) 注释：`;;` 到行尾。注意必须先于 `;` 判断，否则 `;;` 会被
      ;;    当成两个语句结束符。
      while pos < n and peek(0) != 10 { advance(1) }
    } else if is_ident_start(c) {
      ;; 3) 标识符 / 关键字。
      lex_ident()
    } else if is_digit(c) {
      ;; 4) 数字字面量。
      lex_number()
    } else if c == 34 {
      ;; 5) 字符串字面量。
      lex_string()
    } else if match_symbol() == 1 {
      ;; 6) 运算符 / 标点。
      null
    } else {
      ;; 7) 其它字节一律是错误。多字节 UTF-8 出现在字符串/注释之外时
      ;;    会落到这里——语言不允许非 ASCII 标识符。
      diag.error_at(file, line, col_of(pos),
                    string.format("unexpected character 0x{}", [__hex2(c)]))
    }
  };

  ;; 文件尾固定补一个 EOF，parser 不用反复判越界。
  vec.push(tokens, token(TK_EOF, file_id, line, col_of(pos), ""));
  vec.to_array(tokens)
};

export TK_INT, TK_FLOAT, TK_STR, TK_IDENT, TK_OP, TK_PUNCT, TK_EOF,
       INT_MAX, INT_MIN, FLOAT_MAX,
       token, escape_bytes, format_token, tokenize;

let __kind_name = lmb (let k<int>)<str> {
  if k == TK_INT { return "INT" };
  if k == TK_FLOAT { return "FLOAT" };
  if k == TK_STR { return "STR" };
  if k == TK_IDENT { return "IDENT" };
  if k == TK_OP { return "OP" };
  if k == TK_PUNCT { return "PUNCT" };
  if k == TK_EOF { return "EOF" };
  "?"
};
