# -*- coding: utf-8 -*-
"""tools/split_c.py - 把 nblc 生成的单一 C 文件拆成多 TU 以便多线程 gcc。

nblc 仍然只生成一份 C 文本（保持 fixpoint / golden / compare 不变）；
本工具是外部构建加速器：读取生成的 C，按结构拆成
    split.h / globals.c / main.c / part_NNN.c
其中跨 TU 共享的 glue（nb_c_*）以 static inline 放头文件，保持原来的内联水平；
fn_* / init_* 改为外部链接并前置声明；模块全局 nb_mod_* / nbx_g_* 放 globals.c。
只使用标准库的线程池并行调用 cc。
"""

import concurrent.futures
import os
import re
import shutil
import subprocess
import sys

PREAMBLE_MARK = "const char *const nb_file_names[] ="
GLOBAL_RE = re.compile(r"^static NbVal ((?:nb_mod_|nbx_g_)\w+)\b(.*)$")
FUNC_START_RE = re.compile(
    r"^(static\s+)?(NbVal|int64_t|double|int)\s+(nb_\w+|fn_\d+(?:_raw)?|init_\w+|main)\s*\(")


def _find_brace_end(lines, start_line, open_col):
    """从 start_line 的 open_col 处的 '{' 开始，返回闭合 '}' 所在行号（0-based）。"""
    depth = 0
    in_str = False
    in_chr = False
    in_block = False
    in_line = False
    i = start_line
    col = open_col
    while i < len(lines):
        line = lines[i]
        n = len(line)
        while col < n:
            c = line[col]
            nxt = line[col + 1] if col + 1 < n else ""
            if in_line:
                break
            if in_block:
                if c == "*" and nxt == "/":
                    in_block = False
                    col += 2
                    continue
                col += 1
                continue
            if in_str:
                if c == "\\":
                    col += 2
                    continue
                if c == '"':
                    in_str = False
                col += 1
                continue
            if in_chr:
                if c == "\\":
                    col += 2
                    continue
                if c == "'":
                    in_chr = False
                col += 1
                continue
            if c == "/" and nxt == "/":
                in_line = True
                break
            if c == "/" and nxt == "*":
                in_block = True
                col += 2
                continue
            if c == '"':
                in_str = True
                col += 1
                continue
            if c == "'":
                in_chr = True
                col += 1
                continue
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0:
                    return i
            col += 1
        i += 1
        col = 0
        in_line = False
    raise ValueError("unbalanced braces starting at line %d" % (start_line + 1))


def parse_c(text):
    lines = text.split("\n")
    # 1) preamble（includes + 内嵌 nbrt.h）到文件表定义前
    table_start = None
    for i, line in enumerate(lines):
        if line.startswith(PREAMBLE_MARK):
            table_start = i
            break
    if table_start is None:
        raise ValueError("no nb_file_names table found")
    preamble = lines[:table_start]
    table_end = table_start
    while table_end < len(lines) and not lines[table_end].startswith("const int64_t nb_file_count"):
        table_end += 1
    if table_end >= len(lines):
        raise ValueError("no nb_file_count found")
    filetable = lines[table_start:table_end + 1]

    items = []
    i = table_end + 1
    while i < len(lines):
        line = lines[i]
        stripped = line.strip()
        if not stripped:
            i += 1
            continue
        # 前向声明（旧单文件模式）直接丢弃，稍后统一生成
        if re.match(r"^static\s+(?:NbVal|int64_t|double)\s+fn_\d+(?:_raw)?\s*\(", line) and stripped.endswith(";"):
            i += 1
            continue
        mg = GLOBAL_RE.match(line)
        if mg:
            items.append(("global", i, i + 1, line))
            i += 1
            continue
        if line.startswith("static NbVal *const nbx_globals[]"):
            items.append(("groots", i, i + 1, line))
            i += 1
            continue
        if line.startswith("static NbVal ") and stripped.endswith(";"):
            # 其它静态全局声明（理论上没有）
            items.append(("global", i, i + 1, line))
            i += 1
            continue
        mf = FUNC_START_RE.match(line)
        if mf:
            brace_col = line.find("{")
            if brace_col < 0:
                # 极少数情况 '{' 在下一行
                j = i + 1
                while j < len(lines) and "{" not in lines[j]:
                    j += 1
                if j >= len(lines):
                    raise ValueError("no opening brace after %r" % line[:60])
                end = _find_brace_end(lines, j, lines[j].find("{"))
            else:
                end = _find_brace_end(lines, i, brace_col)
            items.append(("func", i, end + 1,
                          "\n".join(lines[i:end + 1])))
            i = end + 1
            continue
        raise ValueError("unexpected top-level line %d: %r" % (i + 1, line[:80]))
    return preamble, filetable, items


def split_text(text, jobs=8):
    preamble, filetable, items = parse_c(text)
    glue = []
    globals_defs = []
    global_names = []
    funcs = []  # (name, text)
    main_items = []
    global_arrays = []
    for kind, _s, _e, payload in items:
        if kind == "groots":
            global_arrays.append(payload[len("static "):] if payload.startswith("static ") else payload)
            continue
        if kind == "global":
            line = payload
            name = GLOBAL_RE.match(line).group(1) if GLOBAL_RE.match(line) else line.split()[2].split(";")[0].split("=")[0]
            global_names.append(name)
            globals_defs.append(line[len("static "):] if line.startswith("static ") else line)
            continue
        line0 = payload.split("\n", 1)[0]
        m = re.match(r"^static\s+(?:NbVal|int64_t|double)\s+(nb_\w+|fn_\d+(?:_raw)?|init_\w+)\s*\(", line0)
        if line0.startswith("int main("):
            main_items.append(payload)
            continue
        if not m:
            raise ValueError("bad func header: %r" % line0[:80])
        name = m.group(1)
        if name.startswith("nb_"):
            # glue：改成 static inline 放头文件，保持跨模块内联
            body = "static inline " + payload[len("static "):] \
                if payload.startswith("static ") else payload
            glue.append(body)
        elif name.startswith("fn_") or name.startswith("init_"):
            body = payload[len("static "):] if payload.startswith("static ") else payload
            funcs.append((name, body))
        else:
            raise ValueError("unknown func %r" % name)

    protos = []
    for name, body in funcs:
        sig = body.split("{", 1)[0].strip()
        protos.append(sig + ";")

    # 按函数体大小均分到 jobs 个桶（贪心最小桶），保持每桶内原顺序
    n = max(1, min(jobs, len(funcs)))
    buckets = [[] for _ in range(n)]
    sizes = [0] * n
    for name, body in funcs:
        k = min(range(n), key=lambda x: sizes[x])
        buckets[k].append((name, body))
        sizes[k] += len(body)
    # 稳定命名：按桶里第一个函数在源顺序中的位置排序
    pos = {name: idx for idx, (name, _b) in enumerate(funcs)}
    buckets = [b for b in buckets if b]
    buckets.sort(key=lambda b: pos[b[0][0]])

    guard = "NBL_SPLIT_H"
    header_lines = [f"#ifndef {guard}", f"#define {guard}"]
    header_lines.extend(preamble)
    if glue:
        header_lines.extend(glue)
    for g in global_names:
        header_lines.append("extern NbVal %s;" % g)
    for ga in global_arrays:
        header_lines.append("extern " + ga.split("=", 1)[0].strip() + ";")
    header_lines.extend(protos)
    header_lines.append(f"#endif /* {guard} */")
    header = "\n".join(header_lines) + "\n"

    files = {"split.h": header}
    files["globals.c"] = '#include "split.h"\n' + "\n".join(globals_defs + global_arrays) + "\n"
    main_text = '#include "split.h"\n' + "\n".join(filetable) + "\n" + "\n\n".join(main_items) + "\n"
    files["main.c"] = main_text
    for idx, bucket in enumerate(buckets):
        name = "part_%03d.c" % idx
        files[name] = '#include "split.h"\n' + "\n\n".join(b for _n, b in bucket) + "\n"
    return files


def split_file(c_path, out_dir, jobs=8):
    with open(c_path, "r", encoding="utf-8") as f:
        text = f.read()
    files = split_text(text, jobs=jobs)
    if os.path.isdir(out_dir):
        shutil.rmtree(out_dir, ignore_errors=True)
    os.makedirs(out_dir, exist_ok=True)
    for name, content in files.items():
        with open(os.path.join(out_dir, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(content)
    return [os.path.join(out_dir, n) for n in sorted(files) if n.endswith(".c")]



def compile_objects(cc, cflags, sources, work_dir, jobs=8):
    """并行把 sources 编译为 work_dir 下 .o；返回 (rc, stderr_text, objs)。"""
    os.makedirs(work_dir, exist_ok=True)
    def one(src):
        obj = os.path.join(work_dir, os.path.splitext(os.path.basename(src))[0] + ".o")
        cmd = [cc] + cflags + ["-c", src, "-o", obj]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        return p.returncode, p.stderr.decode("utf-8", "replace"), obj
    objs = []
    errs = []
    rc = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs)) as ex:
        for r, e, obj in ex.map(one, sources):
            if r != 0:
                rc = r
                errs.append(e)
            else:
                objs.append(obj)
    return rc, "\n".join(errs), objs


def default_jobs():
    import os as _os
    env = _os.environ.get("NB_JOBS", "")
    if env.strip().isdigit() and int(env) > 0:
        return int(env)
    return min(16, _os.cpu_count() or 4)

def compile_sources(cc, cflags, sources, extra_inputs, link_flags, output,
                    work_dir, jobs=8):
    """并行编译 sources（.c）并链接成 output；返回 (rc, stderr_text)。"""
    os.makedirs(work_dir, exist_ok=True)
    objs = []
    def one(src):
        obj = os.path.join(work_dir, os.path.splitext(os.path.basename(src))[0] + ".o")
        cmd = [cc] + cflags + ["-c", src, "-o", obj]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        return p.returncode, p.stderr.decode("utf-8", "replace"), obj
    rc = 0
    errs = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs)) as ex:
        futs = [ex.submit(one, s) for s in sources]
        for fut in futs:
            r, e, obj = fut.result()
            if r != 0:
                rc = r
                errs.append(e)
            else:
                objs.append(obj)
    if rc != 0:
        return rc, "\n".join(errs)
    cmd = [cc] + cflags + objs + list(extra_inputs) + list(link_flags) + ["-o", output]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return p.returncode, p.stderr.decode("utf-8", "replace")


def compile_single_c(cc, cflags, c_path, extra_inputs, link_flags, output,
                     split_dir=None, jobs=8, split_threshold=120000,
                     force_split=False):
    """编译单个生成的 C：足够大时自动拆分成多 TU 并行编译。返回 (rc, stderr)。"""
    size = os.path.getsize(c_path)
    do_split = force_split or (split_dir is not None and size >= split_threshold)
    if not do_split:
        cmd = [cc] + cflags + [c_path] + list(extra_inputs) + list(link_flags) + ["-o", output]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        return p.returncode, p.stderr.decode("utf-8", "replace")
    if split_dir is None:
        split_dir = c_path + ".split"
    sources = split_file(c_path, split_dir, jobs=jobs)
    return compile_sources(cc, cflags, sources, extra_inputs, link_flags,
                           output, os.path.join(split_dir, "obj"), jobs=jobs)


def main(argv=None):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("out_dir")
    ap.add_argument("-j", "--jobs", type=int, default=min(16, os.cpu_count() or 4))
    opts = ap.parse_args(argv)
    sources = split_file(opts.input, opts.out_dir, jobs=opts.jobs)
    for s in sources:
        print(s)
    return 0


if __name__ == "__main__":
    sys.exit(main())
