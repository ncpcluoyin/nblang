;; stage1/lexer.mud — 词法分析（spec/04-interfaces.md §1、§5）
;;
;; 输入是整个文件的字节（nblang 的 str 就是字节串；标识符只允许 ASCII，多字节
;; 字符只出现在字符串与注释里，所以按字节切不会切坏 UTF-8）。输出 token 数组，
;; 最后一个是 EOF。
;;
;; Token 形状（04 §1，用 record 表达）：
;;     record[ kind: "INT", file_id: 0, line: 1, col: 1, text: "42", value: 42 ]
;; * kind：下面七个常量之一，与 stage0 打印的 kind 名字相同；
;; * file_id：文件表下标，0 = 入口文件（04 §1 要求从第一天就有）；
;; * line / col：1 起，col 以字节计；
;; * text：词素原文（含字符串引号、数字的原始写法）；
;; * value：INT/FLOAT 解析后的数值，STR 解码转义后的串，其余 null。
;; 04 §1 里的 loc/len 是指向源码缓冲的 C 指针；nblang 的 str 自带长度，这里
;; 直接存 text，偏移由切片算，不需要额外字段。
;;
;; 依赖：stage1/diag、std/core/string。依赖方向：lexer 在最底层（03 §5），
;; 不 import 其它阶段。
;;
;; 状态：骨架。tokenize 等 S1 第一步实现；对照物是 stage0：
;;     python stage0/nblc.py file.mud -tokens

let diag   = import("diag");
let string = import("std/core/string");

;; 04 §1 的 TokenKind。存名字而不是整数：-tokens 快照直接打印 kind，
;; 名字与 stage0 一致最省事（stage0 的 Token.kind 就是 "INT" 这类字符串）。
let TK_INT   = "INT";
let TK_FLOAT = "FLOAT";
let TK_STR   = "STR";
let TK_IDENT = "IDENT";
let TK_OP    = "OP";
let TK_PUNCT = "PUNCT";
let TK_EOF   = "EOF";

;; 构造一个 token；字段与 04 §1 对齐。
let token = lmb (let kind, let file_id, let line, let col, let text, let value) {
  record[ kind: kind, file_id: file_id, line: line, col: col,
          text: text, value: value ]
};

;; -tokens 的一行（04 §5）：`<kind> <text> @<line>:<col>`。
let format_token = lmb (let tok) {
  string.format("{} {} @{}:{}", [tok.kind, tok.text, tok.line, tok.col])
};

;; 词法入口（04 §3）。text 是整个文件，file 是显示路径（报错用），
;; file_id 是文件表下标。返回 token 数组，含末尾 EOF。
let tokenize = lmb (let text, let file, let file_id) {
  diag.not_implemented("stage1 lexer (tokenize)")
};

export TK_INT, TK_FLOAT, TK_STR, TK_IDENT, TK_OP, TK_PUNCT, TK_EOF,
       token, format_token, tokenize;