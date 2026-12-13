# -*- coding: utf-8 -*-
"""lexer - 把 .mud 源文件按字节切成 token（spec/00-syntax.md §1、04-interfaces.md §1）。

词法单元只有七种：INT / FLOAT / STR / IDENT / OP / PUNCT / EOF。
关键字不单独设 kind：IDENT 是否为关键字由 parser 查表决定（04 §1）。

源文件按**字节**处理：列号 = 距行首的字节数 + 1，因此含中文的行列号会有
偏差，这是规范明确接受的代价（00 §10）。字符串字面量里保存的也是原始字节，
编译到 C 时逐字节转义输出。

两处容易出错的地方，这里写死：

1. `;;` 到行尾是注释；单独的 `;` 是语句结束符，两者不能混。
2. `-` 一律切成 OP，**不**把 `-5` 并成一个负数 token。否则 `a - 5` 会被
   切成 `a` 和 `-5` 两个词，二元减法整个消失。负号并入字面量这件事由
   parser 在"一元减号 + INT 字面量"处做常量折叠，语义等价且没有歧义。
"""

import math
from dataclasses import dataclass

# stage0 目录被加入 sys.path，各模块按顶层模块互相 import（见 nblc.py）。
import messages


# 运算符与标点合并成一张"最长匹配"表。
#
# 顺序很重要：`->` 必须排在 `-` 前面，否则 `0 -> x` 会被切成 `-` 和 `>`。
# 这里在模块加载时按长度从长到短排一次，以后加符号不必手工维护顺序。
_SYMBOLS = tuple(sorted(
    (b"<<", b">>", b"<=", b">=", b"==", b"!=", b"->",
     b"+", b"-", b"*", b"/", b"%", b"&", b"|", b"^", b"~",
     b"<", b">", b"=",
     b"(", b")", b"[", b"]", b"{", b"}",
     b",", b";", b".", b":", b"!"),
    key=len, reverse=True))

# 哪些符号属于"运算符"（TK_OP），其余是标点（TK_PUNCT），与 04 §1 对应。
_OP_TEXTS = frozenset((
    b"<<", b">>", b"<=", b">=", b"==", b"!=",
    b"+", b"-", b"*", b"/", b"%", b"&", b"|", b"^", b"~",
    b"<", b">", b"=",
))

# 标识符首字节与后续字节的判定。语言只允许 ASCII 标识符：UTF-8 只出现在
# 字符串与注释里，因此这里按字节判断不会切坏多字节字符。
_IDENT_START = frozenset(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_")
_IDENT_CONT = _IDENT_START | frozenset(b"0123456789")
_DIGITS = frozenset(b"0123456789")
_HEX = frozenset(b"0123456789abcdefABCDEF")
_WHITESPACE = frozenset(b" \t\r\n")


@dataclass
class Token:
    """一个词法单元。

    kind      : "INT" / "FLOAT" / "STR" / "IDENT" / "OP" / "PUNCT" / "EOF"
    text      : 词素原文（字节，含字符串的引号、数字的原始写法）
    line, col : 1 起；col 以字节计
    file_id   : 文件表下标（0 = 入口文件），报错与模块去重都靠它
    filename  : 文件显示路径，方便直接拼错误消息
    value     : INT -> int，FLOAT -> float，STR -> bytes（已解码转义），其余 None
    """

    kind: str
    text: bytes
    line: int
    col: int
    file_id: int
    filename: str
    value: object = None

    def display(self):
        """把词素转成可打印文本；非法 UTF-8 用替换字符，绝不再抛异常。"""
        return self.text.decode("utf-8", "replace")

    def __repr__(self):  # 调试用
        return "Token(%s, %r, %d:%d)" % (
            self.kind, self.text, self.line, self.col)


class Lexer:
    """一次性的词法分析器。用法：``Lexer(data, path, file_id).tokenize()``。"""

    def __init__(self, data, filename, file_id=0):
        # data 必须是 bytes；调用方（nblc.py / modules.py）负责读文件。
        if isinstance(data, str):
            data = data.encode("utf-8")
        self.data = data
        self.filename = filename
        self.file_id = file_id
        self.pos = 0                  # 当前字节下标
        self.line = 1                 # 当前行号
        self.line_start = 0           # 当前行首的字节下标（算列号用）
        self.tokens = []

    # ---------------------------------------------------------------- 基础动作

    def _error(self, msg, line=None, col=None):
        """报告一个词法错误并返回 False，调用方据此停止扫描。"""
        messages.error(msg, (self.filename, line or self.line, col or self._col()))
        return False

    def _col(self, pos=None):
        """把字节下标换算成 1 起的列号（字节计）。"""
        return (self.pos if pos is None else pos) - self.line_start + 1

    def _peek(self, offset=0):
        """看当前/后面的字节；越界返回 None。"""
        index = self.pos + offset
        if index >= len(self.data):
            return None
        return self.data[index]

    def _advance(self, count=1):
        """前进 count 个字节，途中维护行号与行首位置。"""
        for _ in range(count):
            if self.pos >= len(self.data):
                return
            if self.data[self.pos] == 0x0A:      # '\n'
                self.line += 1
                self.line_start = self.pos + 1
            self.pos += 1

    def _add(self, kind, start, end, value=None):
        """把 [start, end) 这段字节收成一个 token。"""
        self.tokens.append(Token(
            kind=kind,
            text=self.data[start:end],
            line=self._line_at(start),
            col=self._col(start),
            file_id=self.file_id,
            filename=self.filename,
            value=value,
        ))

    def _line_at(self, pos):
        """求某个字节下标所在的行号。

        只在"一行内不会换行"的 token 上调用（数字、标识符、字符串里理论上
        可以出现 \n 转义，但那是两个字节 `\\` `n`，不是真换行），因此可以
        直接用当前行号；这里仍写成独立函数，免得以后加多行字符串时踩坑。
        """
        return self.line

    # ------------------------------------------------------------------ 主循环

    def tokenize(self):
        """切词直到文件尾。出错时记一条 error 并立即返回（nblc 会看计数）。"""
        data = self.data
        n = len(data)
        while self.pos < n:
            c = data[self.pos]

            # 1) 空白（含 \r）；换行只影响行号，不是 token。
            if c in _WHITESPACE:
                self._advance()
                continue

            # 2) 注释：`;;` 到行尾。注意先于 `;` 判断。
            if c == 0x3B and self._peek(1) == 0x3B:      # ';;'
                while self.pos < n and data[self.pos] != 0x0A:
                    self._advance()
                continue

            # 3) 标识符 / 关键字（关键字交给 parser 判断）。
            if c in _IDENT_START:
                self._lex_ident()
                continue

            # 4) 数字字面量（INT 或 FLOAT）。
            if c in _DIGITS:
                if not self._lex_number():
                    return self.tokens
                continue

            # 5) 字符串字面量。
            if c == 0x22:                               # '"'
                if not self._lex_string():
                    return self.tokens
                continue

            # 6) 运算符 / 标点：长匹配优先。
            if self._lex_operator_or_punct():
                continue

            # 7) 其它字节一律是错误。多字节 UTF-8 出现在字符串/注释之外时，
            #    会落到这里——语言不允许非 ASCII 标识符。
            self._error("unexpected character 0x%02x" % c)
            return self.tokens

        # 文件尾固定补一个 EOF，parser 不用反复判越界。
        self.tokens.append(Token("EOF", b"", self.line, self._col(),
                                 self.file_id, self.filename))
        return self.tokens

    # ------------------------------------------------------------------ 各类词

    def _lex_ident(self):
        """标识符：字母或 `_` 开头，后续字母/数字/`_`。"""
        start = self.pos
        self._advance()
        while self.pos < len(self.data) and self.data[self.pos] in _IDENT_CONT:
            self._advance()
        self._add("IDENT", start, self.pos)

    def _lex_operator_or_punct(self):
        """尝试匹配运算符或标点（最长匹配）；成功返回 True。"""
        for symbol in _SYMBOLS:
            if self.data.startswith(symbol, self.pos):
                start = self.pos
                self._advance(len(symbol))
                kind = "OP" if symbol in _OP_TEXTS else "PUNCT"
                self._add(kind, start, self.pos)
                return True
        return False

    def _lex_number(self):
        """数字字面量。

        INT   : ``[0-9]+`` 或 ``0x`` 十六进制
        FLOAT : ``[0-9]+ '.' [0-9]+``，指数部分可选（00 §1）

        规范要求小数点后至少一位，所以 `1.` 是词法错误；`1e10` 因为缺小数点
        也是错误。错误时返回 False，调用方停止扫描。
        """
        start = self.pos
        start_line = self.line
        start_col = self._col()

        # 十六进制整数。0x 后必须至少一个 hex 位。
        if self.data.startswith(b"0x", self.pos) or \
                self.data.startswith(b"0X", self.pos):
            self._advance(2)
            digits_start = self.pos
            while self.pos < len(self.data) and self.data[self.pos] in _HEX:
                self._advance()
            if self.pos == digits_start:
                self._error("hex literal needs at least one digit")
                return False
            text = self.data[start:self.pos]
            self._add("INT", start, self.pos, int(text, 16))
            return True

        while self.pos < len(self.data) and self.data[self.pos] in _DIGITS:
            self._advance()

        # 小数点：必须后面还有数字，否则是词法错误（`1.` / `1.foo`）。
        if self._peek() == 0x2E:                        # '.'
            if self._peek(1) is None or self._peek(1) not in _DIGITS:
                self._error("float literal needs a digit after '.'")
                return False
            self._advance()                             # '.'
            while self.pos < len(self.data) and self.data[self.pos] in _DIGITS:
                self._advance()
            # 指数：e/E [+-]? digits，exponent 数字必须存在。
            if self._peek() in (0x65, 0x45):            # 'e' / 'E'
                save = self.pos
                self._advance()
                if self._peek() in (0x2B, 0x2D):        # '+' / '-'
                    self._advance()
                if self._peek() is None or self._peek() not in _DIGITS:
                    self.pos = save
                    self._error("exponent needs at least one digit")
                    return False
                while (self.pos < len(self.data)
                       and self.data[self.pos] in _DIGITS):
                    self._advance()
            text = self.data[start:self.pos]
            value = float(text.decode("ascii"))
            # 01 §7.2（v3.32）：浮点字面量超出 binary64 范围是编译错误。
            # 否则 -ast 会打印 inf.0，C 产物里的 nb_float(inf) 也会让 cc 报错。
            if not math.isfinite(value):
                self._error("float literal out of range", start_line, start_col)
                return False
            self._add("FLOAT", start, self.pos, value)
            return True

        text = self.data[start:self.pos]
        self._add("INT", start, self.pos, int(text, 10))
        return True

    def _lex_string(self):
        """字符串字面量：转义仅 ``\\" \\\\ \\n \\t \\0 \\xNN``（00 §1）。

        保存解码后的字节；未终止、非法转义、坏 `\\xNN` 都是词法错误。
        """
        start = self.pos
        self._advance()                                 # 开头的引号
        out = bytearray()
        while True:
            if self.pos >= len(self.data):
                self._error("unterminated string literal", self.line,
                            self._col(start))
                return False
            c = self.data[self.pos]
            if c == 0x0A:                               # 字符串里不许裸换行
                self._error("unterminated string literal", self.line,
                            self._col(start))
                return False
            if c == 0x22:                               # 结尾引号
                self._advance()
                break
            if c != 0x5C:                               # 非反斜杠：原样收字节
                out.append(c)
                self._advance()
                continue

            # 反斜杠转义。
            esc_line, esc_col = self.line, self._col()
            self._advance()                             # '\'
            if self.pos >= len(self.data):
                self._error("unterminated string literal", self.line,
                            self._col(start))
                return False
            e = self.data[self.pos]
            if e in (0x22, 0x5C):                       # \"  \\
                out.append(e)
                self._advance()
            elif e == 0x6E:                             # \n
                out.append(0x0A)
                self._advance()
            elif e == 0x74:                             # \t
                out.append(0x09)
                self._advance()
            elif e == 0x30:                             # \0
                out.append(0x00)
                self._advance()
            elif e == 0x78:                             # \xNN
                self._advance()
                digits = self.data[self.pos:self.pos + 2]
                if len(digits) != 2 or any(b not in _HEX for b in digits):
                    self._error("\\x escape needs exactly two hex digits",
                                esc_line, esc_col)
                    return False
                out.append(int(digits, 16))
                self._advance(2)
            else:
                self._error("unknown escape sequence \\%s"
                            % chr(e), esc_line, esc_col)
                return False

        self._add("STR", start, self.pos, bytes(out))
        return True


def tokenize(data, filename, file_id=0):
    """模块级入口，与 spec/04-interfaces.md §3 的签名一致。

    出错不抛异常：错误已经通过 messages.error 记账，返回的 token 列表可能
    不完整（没有 EOF 之后的内容）。调用方检查 messages.counts()。
    """
    return Lexer(data, filename, file_id).tokenize()
