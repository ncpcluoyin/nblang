# -*- coding: utf-8 -*-
"""check.py - VS Code 语法扩展的静态自检。

语法高亮是纯声明式配置，没有可执行代码，出错时往往要装进 VS Code 才看得出来。
这个脚本把能机器检查的部分都提前检查掉：

1. ``package.json`` / ``language-configuration.json`` / ``*.tmLanguage.json``
   是合法 JSON；
2. ``package.json`` 声明的语言 id、``.mud`` 扩展名、语法 scopeName 与实际
   grammar 文件对得上，文件路径都存在；
3. grammar 里每个 ``{"include": "#name"}`` 都能在 ``repository`` 里找到
   （``$self`` / ``$base`` 除外）；
4. 所有 ``match`` / ``begin`` / ``end`` 正则都能编译（用 Python 的 re 做近似
   检查：grammar 里刻意只用 Oniguruma 与 re 的交集语法）；
5. 语言配置的注释符是 ``;;``；
6. 两份示例 .mud 能被 stage0 的 parser 解析（-ast 退 0），顺便证明示例没写错；
7. 用一个简化版 TextMate 扫描器抽查示例里的若干位置，确认"关键字不会被
   函数调用规则抢走、角色名只在 c_bind_* 里高亮"等顺序问题真的成立。

用法::

    python editors/vscode/tests/check.py

退出码 0 = 全部通过；1 = 有检查失败。
"""

import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
EXT_DIR = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(EXT_DIR))

PACKAGE = os.path.join(EXT_DIR, "package.json")
GRAMMAR = os.path.join(EXT_DIR, "syntaxes", "nblang.tmLanguage.json")
LANGUAGE_CONF = os.path.join(EXT_DIR, "language-configuration.json")
SAMPLES = [os.path.join(EXT_DIR, "samples", "demo.mud"),
           os.path.join(EXT_DIR, "samples", "binding.mud"),
           os.path.join(EXT_DIR, "samples", "v4.mud")]

def find_v4_nblc():
    """优先用能解析 v4 新语法的 stage1b 编译器，退化到 stage2 或 stage0。"""
    candidates = [
        (os.path.join(ROOT, "stage2", "bin", "nblc1.exe"), ["-I", os.path.join(ROOT, "stage2")]),
        (os.path.join(ROOT, "stage2", "bin", "nblc1"), ["-I", os.path.join(ROOT, "stage2")]),
        (os.path.join(ROOT, "stage1b", "bin", "nblc.exe"), ["-I", os.path.join(ROOT, "stage1b")]),
        (os.path.join(ROOT, "stage1b", "bin", "nblc"), ["-I", os.path.join(ROOT, "stage1b")]),
    ]
    for path, extra in candidates:
        if os.path.isfile(path):
            return [path] + extra
    return [sys.executable, os.path.join(ROOT, "stage0", "nblc.py")]

NBLC_CMD = find_v4_nblc()

failures = []


def fail(message):
    """记录一条失败；最后统一打印，便于一次改完。"""
    failures.append(message)


def load_json(path, label):
    """读 JSON；失败时记一条错误并返回 None。"""
    if not os.path.isfile(path):
        fail("%s 不存在: %s" % (label, path))
        return None
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as exc:
        fail("%s 不是合法 JSON: %s" % (label, exc))
        return None


def walk_patterns(node):
    """深度遍历 grammar，产出所有 pattern 字典。"""
    if isinstance(node, dict):
        yield node
        for value in node.values():
            yield from walk_patterns(value)
    elif isinstance(node, list):
        for item in node:
            yield from walk_patterns(item)


def check_regexes(grammar):
    """match / begin / end 必须能编译。grammar 只用两边都支持的语法。"""
    for pattern in walk_patterns(grammar):
        for key in ("match", "begin", "end"):
            value = pattern.get(key)
            if not isinstance(value, str):
                continue
            try:
                re.compile(value)
            except re.error as exc:
                fail("%s 正则编译失败: %r (%s)" % (key, value, exc))


def check_includes(grammar):
    """每个 #name 引用都要能在 repository 里解析。"""
    repository = grammar.get("repository") or {}
    names = set(repository)
    if not names:
        fail("grammar.repository 是空的")
        return
    for pattern in walk_patterns(grammar):
        include = pattern.get("include")
        if not isinstance(include, str):
            continue
        if include in ("$self", "$base"):
            continue
        if include.startswith("#"):
            if include[1:] not in names:
                fail("include 指向不存在的规则: %s" % include)
        else:
            # 外部 scope 引用（如 source.c）在纯自包含 grammar 里不该出现。
            fail("grammar 引用了外部 scope: %s" % include)


def check_package(pkg):
    """package.json 与真实文件、grammar 的 scopeName 必须一致。"""
    if pkg is None:
        return
    contributes = pkg.get("contributes") or {}
    languages = contributes.get("languages") or []
    grammars = contributes.get("grammars") or []

    if len(languages) != 1:
        fail("package.json 应该只声明一种语言")
        return
    language = languages[0]
    if language.get("id") != "nblang":
        fail("语言 id 应为 nblang，实际 %r" % language.get("id"))
    if language.get("extensions") != [".mud"]:
        fail(".mud 扩展名没有正确声明")
    conf_path = language.get("configuration")
    if not conf_path or not os.path.isfile(os.path.join(EXT_DIR, conf_path)):
        fail("language configuration 文件不存在: %r" % conf_path)

    if len(grammars) != 1:
        fail("package.json 应该只声明一条 grammar")
        return
    grammar_entry = grammars[0]
    if grammar_entry.get("language") != "nblang":
        fail("grammar 的 language 不是 nblang")
    if grammar_entry.get("scopeName") != "source.nblang":
        fail("grammar 的 scopeName 应为 source.nblang")
    grammar_path = grammar_entry.get("path")
    if not grammar_path or not os.path.isfile(
            os.path.join(EXT_DIR, grammar_path)):
        fail("grammar 文件不存在: %r" % grammar_path)


def check_language_configuration(conf):
    """注释符必须是 ;;（00-syntax.md §0）。"""
    if conf is None:
        return
    comments = conf.get("comments") or {}
    if comments.get("lineComment") != ";;":
        fail("lineComment 应为 ';;'，实际 %r" % comments.get("lineComment"))
    for pair in conf.get("brackets") or []:
        if not isinstance(pair, list) or len(pair) != 2:
            fail("brackets 里有一项不是 [open, close]: %r" % (pair,))


def check_samples():
    """示例必须能被当前支持 v4 语法的 nblc 解析（-ast 只做词法+语法）。"""
    for sample in SAMPLES:
        if not os.path.isfile(sample):
            fail("示例不存在: %s" % sample)
            continue
        proc = subprocess.run(
            NBLC_CMD + ["-ast", sample],
            cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode != 0:
            fail("示例解析失败: %s\n%s" % (
                os.path.relpath(sample, ROOT),
                proc.stderr.decode("utf-8", "replace").strip()))


def compile_rule(rule, repository, depth=0):
    """把一条 TextMate 规则展开成扁平列表，供下面的小扫描器使用。

    TextMate 的匹配顺序是"按书写顺序试，第一个在当前位置命中的算数"。
    这里把 include 就地展开，得到同一顺序的列表；递归 include（嵌套泛型类型）
    用最大展开深度截断，避免静态展开无限递归。
    """
    if depth > 20:
        return []
    include = rule.get("include")
    if isinstance(include, str):
        if include in ("$self", "$base"):
            return []
        if include.startswith("#") and include[1:] in repository:
            return compile_rule(repository[include[1:]], repository, depth + 1)
        return []
    if "match" in rule:
        return [{"kind": "match",
                 "regex": re.compile(rule["match"], re.MULTILINE),
                 "rule": rule}]
    if "begin" in rule:
        children = []
        for child in rule.get("patterns") or []:
            children.extend(compile_rule(child, repository, depth + 1))
        return [{"kind": "begin",
                 "regex": re.compile(rule["begin"], re.MULTILINE),
                 "end": re.compile(rule["end"], re.MULTILINE),
                 "children": children,
                 "rule": rule}]
    if "patterns" in rule:
        result = []
        for child in rule["patterns"]:
            result.extend(compile_rule(child, repository, depth + 1))
        return result
    return []


def mark(scopes, start, end, name):
    """把 [start, end) 的每个字节位置记上 scope；captures 后写覆盖先写。"""
    for offset in range(start, end):
        scopes[offset] = name


def mark_captures(rule, match, scopes, key):
    """按 rule 的 name / captures / beginCaptures / endCaptures 记录 scope。"""
    spec = rule["rule"]
    name = spec.get("name")
    if name:
        start, end = match.span(0)
        mark(scopes, start, end, name)
    for group, capture in (spec.get(key) or {}).items():
        capture_name = capture.get("name")
        if not capture_name:
            continue
        start, end = match.span(int(group))
        if start >= 0:
            mark(scopes, start, end, capture_name)


def scan_text(text, pos, rules, scopes, end_rule=None):
    """简化版 TextMate 扫描器：在当前位置顺序试规则，begin/end 递归。

    只用来验证"哪个字符拿到了哪个 scope"，不实现注入、锚点等高级特性。
    返回扫描结束的位置（遇到 end 或文件尾）。
    """
    while pos < len(text):
        if end_rule is not None:
            match = end_rule["end"].match(text, pos)
            if match and match.end() > pos:
                mark_captures(end_rule, match, scopes, "endCaptures")
                return match.end()

        advanced = False
        for rule in rules:
            match = rule["regex"].match(text, pos)
            if not match or match.end() <= pos:
                continue
            if rule["kind"] == "match":
                mark_captures(rule, match, scopes, "captures")
                pos = match.end()
            else:
                mark_captures(rule, match, scopes, "beginCaptures")
                region_name = rule["rule"].get("name")
                region_start = match.end()
                pos = scan_text(text, region_start, rule["children"],
                                scopes, end_rule=rule)
                if region_name:
                    # 区域整体是 string 之类；嵌套规则与 captures 已写的优先。
                    for offset in range(region_start, pos):
                        scopes.setdefault(offset, region_name)
            advanced = True
            break
        if not advanced:
            pos += 1
    return pos


def check_tokenization(grammar):
    """用简化扫描器在示例上抽查若干位置的 scope，验证规则顺序没有互相盖掉。"""
    repository = grammar.get("repository") or {}
    rules = []
    for pattern in grammar.get("patterns") or []:
        rules.extend(compile_rule(pattern, repository))

    expected = {
        "demo.mud": [
            (";; demo", 0, "comment.line.double-semicolon.nblang"),
            ("42;", 0, "constant.numeric.integer.nblang"),
            ("0x1F", 0, "constant.numeric.hex.nblang"),
            ("1.5e-3", 0, "constant.numeric.float.nblang"),
            ('"escapes', 0, "punctuation.definition.string.begin.nblang"),
            ("\\n", 0, "constant.character.escape.nblang"),
            ("let answer", 4, "variable.other.constant.nblang"),
            ("var x", 4, "variable.other.readwrite.nblang"),
            ("lmb (let a", 0, "keyword.declaration.function.nblang"),
            ("record[", 0, "keyword.declaration.nblang"),
            ("point.x", 6, "variable.other.property.nblang"),
            ("x: 1", 0, "variable.other.property.nblang"),
            ("_ if", 0, "constant.other.wildcard.nblang"),
            ("if v != v", 0, "keyword.control.nblang"),
            ("->", 0, "keyword.operator.nblang"),
            ("and not", 0, "keyword.operator.word.nblang"),
            ("is not", 0, "keyword.operator.word.nblang"),
        ],
        "binding.mud": [
            ('c_header "math.h"', 0, "keyword.other.ffi.nblang"),
            ("c_bind_func", 0, "keyword.other.ffi.nblang"),
            ('"sqrt"', 0, "string.quoted.double.c-symbol.nblang"),
            ("[float]", 1, "support.type.ffi.nblang"),
            ("handle!", 0, "support.type.ffi.nblang"),
            ("c_bind_value", 0, "keyword.other.ffi.nblang"),
            ('"SEEK_SET"', 0, "string.quoted.double.c-symbol.nblang"),
            ("int);", 0, "support.type.ffi.nblang"),
            ("export sqrt", 0, "keyword.declaration.nblang"),
        ],
        "v4.mud": [
            ("let x<int>", 4, "variable.other.constant.nblang"),
            ("x<int>", 2, "entity.name.type.nblang"),
            ("let add = lmb", 0, "storage.type.nblang"),
            ("lmb (let a<int>", 0, "keyword.declaration.function.nblang"),
            (")<int>", 2, "entity.name.type.nblang"),
            ("maybe<str?>", 7, "entity.name.type.nblang"),
            ("str?>", 3, "punctuation.nblang"),
            ("v<vec<int>>", 2, "entity.name.type.nblang"),
            ("vec<int>", 0, "entity.name.type.nblang"),
            ("m<map<str, int>>", 2, "entity.name.type.nblang"),
            ("map<str, int>", 4, "entity.name.type.nblang"),
            ("o<Option<int>>", 2, "entity.name.type.nblang"),
            ("Option<int>", 0, "entity.name.type.nblang"),
            ("record[n:int, name:str]", 0, "keyword.declaration.nblang"),
            ("n:int", 2, "entity.name.type.nblang"),
            ("f<fn(int) -> int>", 2, "entity.name.type.nblang"),
            ("fn(int)", 0, "entity.name.type.nblang"),
            ("3.5<int>", 0, "constant.numeric.float.nblang"),
            ("<int>", 1, "entity.name.type.nblang"),
            ("x<int>", 1, "punctuation.definition.type.begin.nblang"),
            ("x<int>", 5, "punctuation.definition.type.end.nblang"),
            ("v<vec<int>>", 1, "punctuation.definition.type.begin.nblang"),
            ("v<vec<int>>", 5, "punctuation.definition.type.begin.nblang"),
            ("v<vec<int>>", 9, "punctuation.definition.type.end.nblang"),
            ("v<vec<int>>", 10, "punctuation.definition.type.end.nblang"),
            ("3.5<int>", 3, "punctuation.definition.type.begin.nblang"),
            ("3.5<int>", 7, "punctuation.definition.type.end.nblang"),
            ("let Numeric", 0, "storage.type.nblang"),
            ("let Numeric", 4, "entity.name.type.nblang"),
            ("let Point<type> =", 4, "entity.name.type.nblang"),
            ("let Show =", 4, "entity.name.type.nblang"),
            ("trait[", 0, "keyword.declaration.nblang"),
            ("let Show<Point>", 4, "entity.name.type.nblang"),
            ("let Show<Point>", 8, "punctuation.definition.type.begin.nblang"),
            ("let Show<Point>", 9, "entity.name.type.nblang"),
            ("flow<int>[", 0, "keyword.declaration.nblang"),
            ("flow<int>[", 5, "entity.name.type.nblang"),
            ("import io:", 0, "keyword.declaration.nblang"),
            ("import [", 0, "keyword.declaration.nblang"),
            ("|> add_int", 0, "keyword.operator.nblang"),
            ("enum MaybeInt", 0, "keyword.declaration.nblang"),
            ("enum MaybeInt", 5, "entity.name.type.nblang"),
            ("lmb<T:Numeric>", 0, "keyword.declaration.function.nblang"),
            ("lmb<T:Numeric>", 3, "punctuation.definition.type.begin.nblang"),
            ("lmb<T:Numeric>", 4, "entity.name.type.nblang"),
            ("lmb<T:Numeric>", 6, "entity.name.type.nblang"),
            ("lmb<T:Numeric>", 13, "punctuation.definition.type.end.nblang"),
            ("<int, float>", 1, "entity.name.type.nblang"),
            ("<int, float>", 0, "punctuation.definition.type.begin.nblang"),
            ("<int, float>", 11, "punctuation.definition.type.end.nblang"),
            ("defer io.say", 0, "keyword.control.nblang"),
            ("Result<int, str>", 0, "entity.name.type.nblang"),
            ("Result<int, str>", 7, "entity.name.type.nblang"),
        ],
    }

    extra_texts = {
        "legacy_snippet": "let type_name = new_value;\n",
    }
    expected["legacy_snippet"] = [
        # type / new 已从语言里移除，不应再被当成关键字高亮。
        ("type_name", 0, "variable.other.constant.nblang"),
        ("new_value", 0, None),
    ]
    for filename, checks in expected.items():
        if filename in extra_texts:
            text = extra_texts[filename]
        else:
            path = os.path.join(EXT_DIR, "samples", filename)
            if not os.path.isfile(path):
                fail("找不到示例: %s" % path)
                continue
            with open(path, "r", encoding="utf-8") as f:
                text = f.read()
        scopes = {}
        scan_text(text, 0, rules, scopes)
        for needle, delta, want in checks:
            index = text.find(needle)
            if index < 0:
                fail("%s: 示例里找不到 %r" % (filename, needle))
                continue
            offset = index + delta
            got = scopes.get(offset)
            if got != want:
                fail("%s: %r + %d 的 scope 应为 %s，实际 %s（偏移 %d）"
                     % (filename, needle, delta, want, got, offset))


def main():
    pkg = load_json(PACKAGE, "package.json")
    grammar = load_json(GRAMMAR, "nblang.tmLanguage.json")
    conf = load_json(LANGUAGE_CONF, "language-configuration.json")

    check_package(pkg)
    if grammar is not None:
        if grammar.get("scopeName") != "source.nblang":
            fail("grammar.scopeName 应为 source.nblang")
        if not grammar.get("patterns"):
            fail("grammar.patterns 是空的")
        check_includes(grammar)
        check_regexes(grammar)
        check_tokenization(grammar)
    check_language_configuration(conf)
    check_samples()

    if failures:
        print("FAIL: %d 项" % len(failures))
        for message in failures:
            print("  - %s" % message)
        return 1
    print("PASS: nblang VS Code 扩展自检通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())