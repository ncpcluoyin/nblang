# -*- coding: utf-8 -*-
"""检查 stage2 源码的函数注解覆盖情况。

扫描 stage2/*.mud 与 stage2/std/core/*.mud 中的 `let name = lmb (...)`
声明（跳过 `;;` 注释与字符串），统计函数总数、已完成返回注解的数量，
并输出仍未注解的函数清单。

已知设计性未注解区域（异构 AST / 泛型容器）：
  - stage2/parser.mud（AST 节点异构）
  - stage2/emit_c.mud 的 __emit_typed_export（异构 AST 动态边界）
  - stage2/std/core/{vec,map,option}.mud（泛型容器/可空值内部实现）
  - stage2/std/core/{string,io}.mud 中多态/动态签名（to_string/read_byte）
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STAGE2 = os.path.join(ROOT, "stage2")

ALLOW_UNANNOTATED = {
    "parser.mud",
    "emit_c.mud",
    os.path.join("std", "core", "vec.mud"),
    os.path.join("std", "core", "map.mud"),
    os.path.join("std", "core", "option.mud"),
    os.path.join("std", "core", "string.mud"),
    os.path.join("std", "core", "io.mud"),
}


def strip_comments_and_strings(text):
    out = []
    i = 0
    n = len(text)
    in_str = False
    while i < n:
        c = text[i]
        if in_str:
            if c == "\\" and i + 1 < n:
                out.append("  ")
                i += 2
                continue
            if c == '"':
                in_str = False
                out.append('"')
            else:
                out.append(" ")
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append('"')
            i += 1
            continue
        if c == ";" and i + 1 < n and text[i + 1] == ";":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def scan_file(path):
    text = open(path, "r", encoding="utf-8").read().replace("\r\n", "\n")
    code = strip_comments_and_strings(text)
    funcs = []
    for m in re.finditer(r"\blet\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*lmb\b", code):
        name = m.group(1)
        j = m.end()
        while j < len(code) and code[j].isspace():
            j += 1
        if j >= len(code) or code[j] != "(":
            continue
        depth = 0
        end = None
        k = j
        while k < len(code):
            if code[k] == "(":
                depth += 1
            elif code[k] == ")":
                depth -= 1
                if depth == 0:
                    end = k
                    break
            k += 1
        if end is None:
            continue
        t = end + 1
        while t < len(code) and code[t].isspace():
            t += 1
        annotated = t < len(code) and code[t] == "<"
        funcs.append((name, annotated))
    return funcs


def main(argv=None):
    files = []
    for name in sorted(os.listdir(STAGE2)):
        if name.endswith(".mud"):
            files.append(os.path.join(STAGE2, name))
    std_dir = os.path.join(STAGE2, "std", "core")
    if os.path.isdir(std_dir):
        for name in sorted(os.listdir(std_dir)):
            if name.endswith(".mud"):
                files.append(os.path.join(std_dir, name))

    bad = []
    total = 0
    done = 0
    for path in files:
        funcs = scan_file(path)
        if not funcs:
            continue
        un = [n for n, ok in funcs if not ok]
        total += len(funcs)
        done += len(funcs) - len(un)
        rel = os.path.relpath(path, STAGE2)
        if un:
            print("%-24s %3d/%-3d unannotated: %s"
                  % (rel, len(funcs) - len(un), len(funcs), ", ".join(un)))
            if rel not in ALLOW_UNANNOTATED:
                bad.append(rel)
        else:
            print("%-24s %3d/%-3d" % (rel, len(funcs), len(funcs)))
    print("total: %d/%d annotated (%.1f%%)"
          % (done, total, 100.0 * done / total if total else 100.0))
    if bad:
        sys.stderr.write("check_static: unexpected unannotated file(s): %s\n"
                         % ", ".join(bad))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
