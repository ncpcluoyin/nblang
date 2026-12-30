# -*- coding: utf-8 -*-
"""v4 语法/静态检查/显式转换的最小回归。"""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BUILD = os.path.join(ROOT, "build", "v4tests")
CC = os.environ.get("CC", "gcc")


def run(cmd, cwd=ROOT, env=None):
    p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, env=env)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def stage_root_for(nblc):
    p = os.path.abspath(nblc).replace("\\", "/")
    if "/stage2/" in p:
        return os.path.join(ROOT, "stage2")
    return os.path.join(ROOT, "stage1b")


def main():
    nblc = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        ROOT, "stage1b", "bin", "nblc.exe" if os.name == "nt" else "nblc")
    stage_root = stage_root_for(nblc)
    os.makedirs(BUILD, exist_ok=True)
    fails = []

    def check(name, src, want_rc, want_out=None, want_err=None, run_it=False):
        path = os.path.join(BUILD, name + ".mud")
        with open(path, "w", encoding="utf-8") as f:
            f.write(src)
        if run_it:
            exe = os.path.join(BUILD, name + ".exe" if os.name == "nt" else name)
            rc, out, err = run([sys.executable, os.path.join(ROOT, "build.py"),
                                path, "--nblc", nblc, "-o", exe, "--run"])
        else:
            rc, out, err = run([nblc, os.path.basename(path), "-I",
                                stage_root, "-c"],
                               cwd=BUILD)
        if rc != want_rc:
            fails.append("%s: rc=%d want %d\nstdout=%s\nstderr=%s" %
                         (name, rc, want_rc, out, err))
            return
        if want_out is not None and out != want_out:
            fails.append("%s: stdout=%r want %r" % (name, out, want_out))
        if want_err is not None and want_err not in err:
            fails.append("%s: stderr=%r missing %r" % (name, err, want_err))
        print("PASS v4/%s" % name)

    check("syntax", """
let a<int> = 1;
let b<float> = 123<float>;
let c = 1.0e3<int>;
let f = lmb { x + 1 }<int>(let x<int>);
let g = lmb<int>(let y<int>){ y };
let h = (a)<float>;
let main = lmb () { 0 };
export main;
""", 0)

    check("run", """
let io = import("std/core/io");
let add = lmb(let a<int,float>, let b<int,float>)<int,float> { a + b };
let main = lmb () {
  io.say(add(1, 2));
  io.say(add(1, 2.5));
  io.say(7.9<int>);
  io.say(3<float>);
  0
};
export main;
""", 0, want_out="3\n3.5\n7\n3\n", run_it=True)

    check("bad_annot", """
let main = lmb () { let x<int> = "s"; x };
export main;
""", 1, want_err="type mismatch")

    check("bad_call", """
let f = lmb(let a<int>){ a };
let main = lmb () { f("x") };
export main;
""", 1, want_err="type mismatch")

    check("bad_cast", """
let main = lmb () { "x"<int> };
export main;
""", 1, want_err="invalid cast")

    check("mono", """
let io = import("std/core/io");
let add = lmb(let a<int,float>, let b<int,float>)<int,float> { a + b };
let main = lmb () {
  io.say(add(1, 2));
  io.say(add(1, 2.5));
  io.say(add(2.5, 1));
  io.say(add(2.5, 2.5));
  0
};
export main;
""", 0, want_out="3\n3.5\n3.5\n5\n", run_it=True)

    check("bad_set_arg", """
let add = lmb(let a<int,float>, let b<int,float>)<int,float> { a + b };
let main = lmb () { add("x", 1) };
export main;
""", 1, want_err="type mismatch")

    check("bad_arr_annot", """
let main = lmb () { let a<arr<int>> = ["x"]; 0 };
export main;
""", 1, want_err="type mismatch")

    check("complex_annot", """
let main = lmb () {
  let a<arr<int>> = [1, 2];
  let r<record[x: int, y: str]> = record[x: 1, y: "ok"];
  let f<fn(int)<int>> = lmb(let z<int>)<int> { z + 1 };
  0
};
export main;
""", 0)

    check("bad_op", """
let f = lmb(let x<int>)<int> { x + "s" };
let main = lmb () { f(1) };
export main;
""", 1, want_err="type mismatch")

    check("fs_append_file", """
let io = import("std/core/io");
let fs = import("std/core/fs");
let option = import("std/core/option");
let array = import("std/core/array");
let main = lmb ()<int> {
  fs.write_file("build/tmp_append.txt", "a");
  fs.append_file("build/tmp_append.txt", "b");
  io.say(fs.read_file("build/tmp_append.txt"));
  fs.copy_file("build/tmp_append.txt", "build/tmp_copy.txt");
  io.say(fs.read_file("build/tmp_copy.txt"));
  io.say(fs.file_size("build/tmp_append.txt"));
  io.say(fs.remove_file("build/tmp_copy.txt"));
  io.say(fs.file_exists("build/tmp_copy.txt"));
  let gone<Option<str>> = fs.read_file_opt("build/tmp_copy.txt");
  io.say(option.is_none(gone));
  io.say(fs.file_size("build/tmp_copy.txt"));
  io.say(fs.remove_file("build/tmp_copy.txt"));
  let ls<arr<str>> = fs.read_lines("build/tmp_append.txt");
  io.say(array.len(ls));
  io.say(ls[0]);
  fs.write_lines("build/tmp_lines.txt", ["x", "y"]);
  io.say(fs.read_file("build/tmp_lines.txt"));
  io.say(fs.rename_file("build/tmp_append.txt", "build/tmp_renamed.txt"));
  io.say(fs.file_exists("build/tmp_append.txt"));
  io.say(fs.read_file("build/tmp_renamed.txt"));
  io.say(fs.remove_file("build/tmp_renamed.txt"));
  0
};
export main;
""", 0, want_out="ab\nab\n2\n1\n0\n1\n-1\n0\n1\nab\nx\ny\n1\n0\nab\n1\n", run_it=True)

    check("io_ops", """
let io = import("std/core/io");
let fs = import("std/core/fs");
let gc = import("std/core/gc");
let main = lmb ()<int> {
  let args<arr<str>> = io.arguments();
  let tty<int> = io.isatty(1);
  let env<str?> = io.environment("NBLANG_NOPE");
  let path<str> = io.executable_path();
  let exists<int> = fs.file_exists("README.md");
  let ropt<Option<str>> = fs.read_file_opt("README.md");
  let sin<record[fd: int]> = io.stdin;
  let sout<record[fd: int]> = io.stdout;
  let serr<record[fd: int]> = io.stderr;
  let raw<str> = io.read_fd(0, 1);
  let line<str?> = io.read_line(io.stdin);
  let lineopt<Option<str>> = io.read_line_opt(io.stdin);
  let byteopt<Option<int>> = io.read_byte_opt(io.stdin);
  let all<str> = io.read_all(io.stdin);
  let go<int> = gc.on();
  gc.enable();
  gc.limit(1000000);
  let c<int> = gc.collect();
  io.say("x");
  0
};
export main;
""", 0)

    check("bad_io_field", """
let io = import("std/core/io");
let main = lmb ()<int> {
  let x<str> = io.stdin;
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_io_arg", """
let io = import("std/core/io");
let main = lmb ()<int> {
  io.read_fd("x", 1);
  io.read_line_opt("x");
  fs.read_file_opt(1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("auto_gen", """
let io = import("std/core/io");
let add = lmb(let a, let b) { a + b };
let main = lmb () {
  io.say(add(1, 2));
  io.say(add(1, 2.5));
  0
};
export main;
""", 0, want_out="3\n3.5\n", run_it=True)

    check("auto_gen_strict", """
let io = import("std/core/io");
let add = lmb(let a, let b) { a + b };
let main = lmb ()<int> {
  io.say(add(1, 2));
  io.say(add(1, 2.5));
  0
};
export main;
""", 0, want_out="3\n3.5\n", run_it=True)

    check("vec_ops", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  let x<int> = vec.get(v, 0);
  vec.set(v, 1, 3);
  let p<int> = vec.pop(v);
  let a<arr<int>> = vec.to_array(v);
  let n<int> = vec.len(v);
  vec.reserve(v, 4);
  0
};
export main;
""", 0)

    check("vec_annot", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  let x<int> = vec.get(v, 0);
  let n<int> = vec.len(v);
  0
};
export main;
""", 0)

    check("bad_vec_annot", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("vec_pop_opt", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let option = import("std/core/option");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 7);
  let a<Option<int>> = vec.pop_opt(v);
  let b<Option<int>> = vec.pop_opt(v);
  io.say(option.unwrap(a));
  io.say(option.is_none(b));
  0
};
export main;
""", 0, want_out="7\n1\n", run_it=True)

    check("vec_get_opt", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let option = import("std/core/option");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 3);
  let a<Option<int>> = vec.get_opt(v, 0);
  let b<Option<int>> = vec.get_opt(v, 5);
  io.say(option.unwrap_or(a, -1));
  io.say(option.is_none(b));
  0
};
export main;
""", 0, want_out="3\n1\n", run_it=True)

    check("bad_vec_push", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v = vec.new();
  vec.push(v, 1);
  vec.push(v, "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("strict_var_unify", """
let main = lmb ()<int> {
  let g = c_bind_func("nb_arr_grow", [value, value], value);
  let s = c_bind_func("nb_set_at", [value, value, value], none);
  let fill = c_bind_func("nb_filled", [value, value], value);
  let a = g([], 1);
  s(a, 0, fill(2, null));
  0
};
export main;
""", 0)

    check("panic_repeat_neg", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.repeat("a", -1);
  0
};
export main;
""", 2, want_err="repeat: negative count", run_it=True)

    check("panic_pad_fill", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.pad_left("a", 3, "xx");
  0
};
export main;
""", 2, want_err="fill must be one byte", run_it=True)

    check("panic_to_int_range", """
let typ = import("std/core/type");
let main = lmb ()<int> {
  typ.to_int(1.0e300);
  0
};
export main;
""", 2, want_err="to_int: float out of int range", run_it=True)

    check("panic_cast_float_range", """
let main = lmb ()<int> {
  let x<float> = 1.0e300;
  let y<int> = x<int>;
  y
};
export main;
""", 2, want_err="cast: float out of int range", run_it=True)

    check("panic_cast_nan", """
let main = lmb ()<int> {
  let z<float> = 0.0;
  let x<float> = z / z;
  let y<int> = x<int>;
  y
};
export main;
""", 2, want_err="cast: float out of int range", run_it=True)

    check("panic_parse_int_invalid", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.parse_int(" 12x ");
  0
};
export main;
""", 2, want_err="parse_int: invalid integer", run_it=True)

    check("panic_parse_int_overflow", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.parse_int("9223372036854775808");
  0
};
export main;
""", 2, want_err="parse_int: overflow", run_it=True)

    check("panic_option_unwrap", """
let option = import("std/core/option");
let main = lmb ()<int> {
  option.unwrap(option.none());
  0
};
export main;
""", 2, want_err="option: unwrap on none", run_it=True)

    check("panic_option_expect", """
let option = import("std/core/option");
let main = lmb ()<int> {
  option.expect(option.none(), "bad opt");
  0
};
export main;
""", 2, want_err="bad opt", run_it=True)

    check("panic_vec_get_empty", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.get(v, 0);
  0
};
export main;
""", 2, want_err="vec: index out of range", run_it=True)

    check("panic_split_once_empty", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.split_once("abc", "");
  0
};
export main;
""", 2, want_err="empty separator", run_it=True)

    check("panic_array_min_empty", """
let array = import("std/core/array");
let main = lmb ()<int> {
  let a<arr<int>> = array.filled(0, 0);
  array.min(a);
  0
};
export main;
""", 2, want_err="min: empty", run_it=True)

    check("panic_vec_min_empty", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.min(v);
  0
};
export main;
""", 2, want_err="vec: empty", run_it=True)

    check("panic_vec_slice_range", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.slice(v, 1, 0);
  0
};
export main;
""", 2, want_err="vec: slice out of range", run_it=True)

    check("panic_vec_first_empty", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.first(v);
  0
};
export main;
""", 2, want_err="vec: empty", run_it=True)

    check("panic_array_first_empty", """
let array = import("std/core/array");
let main = lmb ()<int> {
  let a<arr<int>> = array.filled(0, 0);
  array.first(a);
  0
};
export main;
""", 2, want_err="first: empty", run_it=True)

    check("panic_string_split_at_range", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.split_at("a", 2);
  0
};
export main;
""", 2, want_err="split_at: out of range", run_it=True)

    check("panic_vec_resize_neg", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.resize(v, -1, 0);
  0
};
export main;
""", 2, want_err="vec: negative size", run_it=True)

    check("panic_vec_insert_range", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.insert_at(v, 1, 9);
  0
};
export main;
""", 2, want_err="vec: index out of range", run_it=True)

    check("panic_splitn_max", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.splitn("a", ":", 0);
  0
};
export main;
""", 2, want_err="splitn: max must be positive", run_it=True)

    check("panic_vec_remove_range", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.remove_at(v, 0);
  0
};
export main;
""", 2, want_err="vec: index out of range", run_it=True)

    check("panic_splitn_empty", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.splitn("a", "", 2);
  0
};
export main;
""", 2, want_err="splitn: empty separator", run_it=True)

    check("panic_rfind_range", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.rfind("abc", "b", 4);
  0
};
export main;
""", 2, want_err="rfind: from out of range", run_it=True)

    check("cbind_static", """
let main = lmb ()<int> {
  let at_opt = c_bind_func("nb_at_opt", [value, value], value);
  let o<Option<int>> = at_opt([1, 2], 0);
  let g = c_bind_field("struct S", "x", int);
  let gs = c_bind_field_set("struct S", "x", int);
  let d = c_bind_deref("int", int);
  let ds = c_bind_deref_set("int", int);
  let a = c_bind_alloc("struct S");
  let h = a();
  let y<int> = g(h);
  gs(h, 4);
  ds(h, 5);
  let w<int> = d(h);
  let v = c_bind_value("errno", int);
  let z<int> = v;
  y + w + z
};
export main;
""", 0)

    check("bad_cbind_static", """
let main = lmb ()<int> {
  let f = c_bind_func("nb_file_exists", [value], value);
  let x<int> = f(1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("to_string_scalars", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.to_string(42));
  io.say(string.to_string(2.5));
  io.say(string.to_string("hi"));
  io.say(string.to_string(null));
  0
};
export main;
""", 0, want_out="42\n2.5\nhi\nnull\n", run_it=True)

    check("format_edges", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.format("plain", []));
  io.say(string.format("x{}y", [5]));
  io.say(string.format("{}", ["z"]));
  io.say(string.format("{{}}", []));
  io.say(string.format("{}: {}", [1, 2]));
  io.say(string.format("{} {} {}", [1, 2, 3]));
  0
};
export main;
""", 0, want_out="plain\nx5y\nz\n{}\n1: 2\n1 2 3\n", run_it=True)

    check("to_string_limits", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.to_string(0 - 9223372036854775807 - 1));
  io.say(string.to_string(9223372036854775807));
  0
};
export main;
""", 0, want_out="-9223372036854775808\n9223372036854775807\n", run_it=True)

    check("vec_grow_many", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  var i = 0;
  while i < 1000 {
    vec.push(v, i);
    i = i + 1
  };
  io.say(vec.len(v));
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 999));
  io.say(vec.pop(v));
  io.say(vec.len(v));
  0
};
export main;
""", 0, want_out="1000\n0\n999\n999\n999\n", run_it=True)

    check("map_hash_large", """
let io = import("std/core/io");
let string = import("std/core/string");
let map = import("std/core/map");
let main = lmb ()<int> {
  let m = map.new();
  var i = 0;
  while i < 100 {
    map.put(m, string.format("k{}", [i]), i);
    i = i + 1
  };
  io.say(map.len(m));
  io.say(map.get(m, "k42"));
  io.say(map.has(m, "k99"));
  io.say(map.has(m, "nope"));
  map.remove(m, "k42");
  io.say(map.has(m, "k42"));
  io.say(map.get(m, "k99"));
  0
};
export main;
""", 0, want_out="100\n42\n1\n0\n0\n99\n", run_it=True)

    check("format_int_limits", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.format("{}", [0 - 9223372036854775807 - 1]));
  io.say(string.format("{}", [9223372036854775807]));
  io.say(string.format("v={} end", [0 - 9223372036854775807 - 1]));
  io.say(string.format("{}:{}", [0 - 9223372036854775807 - 1, 9223372036854775807]));
  0
};
export main;
""", 0, want_out="-9223372036854775808\n9223372036854775807\nv=-9223372036854775808 end\n-9223372036854775808:9223372036854775807\n", run_it=True)

    check("format_multi_scalars", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.format("{} {} {} {}", [1, 2.5, "x", null]));
  io.say(string.format("a{}b{}c{}", [2.5, null, -3]));
  0
};
export main;
""", 0, want_out="1 2.5 x null\na2.5bnullc-3\n", run_it=True)

    check("format_single_literals", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.format("a{}b", [1]));
  io.say(string.format("a{}b", [2.5]));
  io.say(string.format("a{}b", ["s"]));
  io.say(string.format("a{}b", [null]));
  0
};
export main;
""", 0, want_out="a1b\na2.5b\nasb\nanullb\n", run_it=True)

    check("map_remove_opt_order", """
let io = import("std/core/io");
let map = import("std/core/map");
let option = import("std/core/option");
let main = lmb ()<int> {
  let m = map.new();
  map.put(m, "a", 1);
  map.put(m, "b", 2);
  map.put(m, "c", 3);
  let x = map.remove_opt(m, "b");
  io.say(option.unwrap(x));
  io.say(option.is_none(map.remove_opt(m, "z")));
  io.say(map.get(m, "a"));
  io.say(map.has(m, "b"));
  io.say(map.get(m, "c"));
  0
};
export main;
""", 0, want_out="2\n1\n1\n0\n3\n", run_it=True)

    check("map_clone_extend_values", """
let io = import("std/core/io");
let array = import("std/core/array");
let map = import("std/core/map");
let main = lmb ()<int> {
  let a = map.new();
  map.put(a, "x", 1);
  map.put(a, "y", 2);
  let b = map.clone(a);
  map.put(b, "z", 3);
  io.say(map.len(a));
  io.say(map.len(b));
  io.say(map.get(b, "x"));
  let c = map.new();
  map.put(c, "w", 9);
  map.extend(c, a);
  io.say(map.get(c, "x"));
  io.say(map.get(c, "w"));
  let vs = map.values(c);
  io.say(array.len(vs));
  io.say(array.at(vs, 0));
  io.say(array.at(vs, 1));
  io.say(array.at(vs, 2));
  0
};
export main;
""", 0, want_out="2\n3\n1\n1\n9\n3\n9\n1\n2\n", run_it=True)

    check("option_combinators", """
let io = import("std/core/io");
let array = import("std/core/array");
let option = import("std/core/option");
let main = lmb ()<int> {
  let m = option.some(2);
  let n = option.none();
  let inc = lmb (let x<int>)<int> { x + 1 };
  io.say(option.unwrap(option.map(m, inc)));
  io.say(option.is_none(option.map(n, inc)));
  io.say(option.unwrap_or(option.map(n, inc), 9));
  io.say(option.unwrap(option.filter(m, lmb (let x<int>)<int> { x > 1 })));
  io.say(option.is_none(option.filter(m, lmb (let x<int>)<int> { x > 5 })));
  io.say(option.unwrap(option.and_then(m, lmb (let x<int>)<Option<int>> { option.some(x * 10) })));
  io.say(option.is_none(option.and_then(n, lmb (let x<int>)<Option<int>> { option.some(x) })));
  io.say(option.unwrap(option.or_else(n, lmb ()<Option<int>> { option.some(7) })));
  io.say(option.unwrap(option.or_else(m, lmb ()<Option<int>> { option.some(8) })));
  io.say(option.unwrap(option.or_with(n, option.some(5))));
  io.say(option.unwrap(option.or_with(m, option.some(5))));
  io.say(option.unwrap(option.flatten(option.some(option.some(4)))));
  io.say(option.is_none(option.flatten(option.none())));
  io.say(option.unwrap(option.zip(option.some(3), option.some(4), lmb (let a<int>, let b<int>)<int> { a * b })));
  io.say(option.is_none(option.zip(n, option.some(4), lmb (let a<int>, let b<int>)<int> { a * b })));
  io.say(option.unwrap(option.xor(n, option.some(6))));
  io.say(option.is_none(option.xor(m, option.some(6))));
  io.say(option.unwrap_or_else(n, lmb ()<int> { 11 }));
  io.say(option.map_or(m, 0, lmb (let x<int>)<int> { x + 5 }));
  io.say(option.map_or(n, 0, lmb (let x<int>)<int> { x + 5 }));
  io.say(option.map_or_else(n, lmb ()<int> { 12 }, lmb (let x<int>)<int> { x + 5 }));
  io.say(option.contains(m, 2));
  io.say(option.contains(m, 3));
  io.say(option.expect(m, "bad"));
  let a1 = option.to_array(m);
  io.say(array.len(a1));
  io.say(array.at(a1, 0));
  let a0 = option.to_array(n);
  io.say(array.len(a0));
  0
};
export main;
""", 0, want_out="3\n1\n9\n2\n1\n20\n1\n7\n2\n5\n2\n4\n1\n12\n1\n6\n1\n11\n7\n0\n12\n1\n0\n2\n1\n2\n0\n", run_it=True)

    check("option_static_combinators", """
let io = import("std/core/io");
let array = import("std/core/array");
let string = import("std/core/string");
let option = import("std/core/option");
let inc = lmb (let o<Option<int>>)<Option<int>> {
  option.map(o, lmb (let x<int>)<int> { x + 1 })
};
let tostr = lmb (let o<Option<int>>)<Option<str>> {
  option.map(o, lmb (let x<int>)<str> { string.format("v={}", [x]) })
};
let main = lmb ()<int> {
  let a<Option<int>> = inc(option.some(4));
  io.say(option.unwrap(a));
  let n<Option<int>> = option.none();
  io.say(option.is_none(inc(n)));
  let s<Option<str>> = tostr(option.some(7));
  io.say(option.unwrap(s));
  let f<Option<int>> = option.filter(a, lmb (let x<int>)<int> { x > 3 });
  io.say(option.unwrap_or(f, -1));
  let z<Option<int>> = option.and_then(a, lmb (let x<int>)<Option<int>> { option.some(x * 2) });
  io.say(option.unwrap(z));
  let e<Option<int>> = option.or_else(n, lmb ()<Option<int>> { option.some(9) });
  io.say(option.unwrap(e));
  let w<Option<int>> = option.or_with(n, option.some(8));
  io.say(option.unwrap(w));
  let fl<Option<int>> = option.flatten(option.some(option.some(6)));
  io.say(option.unwrap(fl));
  let zp<Option<int>> = option.zip(option.some(3), option.some(4), lmb (let x<int>, let y<int>)<int> { x + y });
  io.say(option.unwrap(zp));
  let xo<Option<int>> = option.xor(n, option.some(5));
  io.say(option.unwrap(xo));
  io.say(option.contains(a, 5));
  let xs<arr<int>> = option.to_array(a);
  io.say(array.at(xs, 0));
  io.say(option.unwrap_or_else(n, lmb ()<int> { 11 }));
  io.say(option.map_or(a, 0, lmb (let x<int>)<int> { x + 2 }));
  io.say(option.map_or_else(n, lmb ()<int> { 12 }, lmb (let x<int>)<int> { x + 2 }));
  0
};
export main;
""", 0, want_out="5\n1\nv=7\n5\n10\n9\n8\n6\n7\n5\n1\n5\n11\n7\n12\n", run_it=True)

    check("string_eq_edges", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say("" == "");
  io.say("abc" == "abc");
  io.say("abc" != "abd");
  io.say("0123456789abcdef" == "0123456789abcdef");
  io.say("0123456789abcdefX" == "0123456789abcdefY");
  io.say("0123456789abcdefX" == "0123456789abcdefX");
  let a = string.slice("xxhello world 0123456789", 2, 24);
  let b = string.slice("yyhello world 0123456789", 2, 24);
  let c = string.slice("zzhello world 012345678X", 2, 24);
  io.say(a == b);
  io.say(a == c);
  let n<str?> = null;
  io.say(n == null);
  io.say(n != null);
  0
};
export main;
""", 0, want_out="1\n1\n1\n1\n0\n1\n1\n0\n1\n0\n", run_it=True)

    check("format_braces_mix", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.format("{{}} {}", [7]));
  io.say(string.format("a{{b}}c{}", [8]));
  io.say(string.format("{{{}}}", [9]));
  io.say(string.format("{} {{x}} {}", ["a", "b"]));
  io.say(string.format("pre{{mid}}post {}", ["tail"]));
  0
};
export main;
""", 0, want_out="{} 7\na{b}c8\n{9}\na {x} b\npre{mid}post tail\n", run_it=True)

    check("map_churn_reinsert", """
let io = import("std/core/io");
let string = import("std/core/string");
let map = import("std/core/map");
let main = lmb ()<int> {
  let m = map.new();
  var i = 0;
  while i < 120 {
    map.put(m, string.format("k{}", [i]), i);
    i = i + 1
  };
  i = 0;
  while i < 120 {
    if i % 2 == 0 { map.remove(m, string.format("k{}", [i])) };
    i = i + 1
  };
  var ok = 0;
  i = 0;
  while i < 120 {
    let k = string.format("k{}", [i]);
    if i % 2 == 0 {
      if map.has(m, k) == 0 { ok = ok + 1 }
    } else {
      if map.get(m, k) == i { ok = ok + 1 }
    };
    i = i + 1
  };
  i = 0;
  while i < 120 {
    if i % 2 == 0 { map.put(m, string.format("k{}", [i]), i * 10) };
    i = i + 1
  };
  io.say(ok);
  io.say(map.len(m));
  io.say(map.get(m, "k0"));
  io.say(map.get(m, "k118"));
  io.say(map.get(m, "k119"));
  0
};
export main;
""", 0, want_out="120\n120\n0\n1180\n119\n", run_it=True)

    check("vec_ops_extra", """
let io = import("std/core/io");
let array = import("std/core/array");
let option = import("std/core/option");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.reserve(v, 3);
  io.say(vec.len(v));
  vec.push(v, 5);
  vec.push(v, 1);
  vec.push(v, 3);
  io.say(vec.get(v, 1));
  vec.set(v, 1, 4);
  io.say(vec.get(v, 1));
  io.say(vec.get_or(v, 9, -1));
  io.say(option.is_none(vec.get_opt(v, 9)));
  io.say(option.unwrap(vec.get_opt(v, 2)));
  io.say(option.unwrap(vec.first_opt(v)));
  io.say(option.unwrap(vec.last_opt(v)));
  let a = vec.to_array(v);
  io.say(array.len(a));
  io.say(array.at(a, 1));
  vec.insert_at(v, 0, 2);
  io.say(vec.len(v));
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 3));
  io.say(vec.remove_at(v, 2));
  io.say(vec.contains(v, 5));
  io.say(vec.index_of(v, 3));
  io.say(vec.count(v, 5));
  vec.swap(v, 0, 2);
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 2));
  vec.reverse(v);
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 2));
  io.say(vec.sum(v));
  io.say(vec.product(v));
  io.say(vec.min(v));
  io.say(vec.max(v));
  vec.push(v, 3);
  io.say(vec.last_index_of(v, 3));
  let so = vec.sorted(v);
  io.say(vec.get(so, 1));
  io.say(vec.get(so, 3));
  io.say(option.unwrap(vec.find_opt(v, 3)));
  io.say(option.unwrap(vec.find_last_opt(v, 3)));
  let u = vec.unique(v);
  io.say(vec.len(u));
  io.say(vec.get(u, 1));
  let sl = vec.slice(v, 1, 3);
  io.say(vec.len(sl));
  io.say(vec.get(sl, 0));
  let cl = vec.clone(v);
  vec.push(cl, 9);
  io.say(vec.len(v));
  io.say(vec.len(cl));
  let ct = vec.concat(sl, cl);
  io.say(vec.len(ct));
  io.say(vec.get(ct, 0));
  io.say(vec.get(ct, 1));
  io.say(vec.get(ct, 2));
  vec.clear(v);
  io.say(vec.len(v));
  io.say(vec.is_empty(v));
  let r = vec.new();
  vec.resize(r, 3, 7);
  io.say(vec.len(r));
  io.say(vec.get(r, 2));
  vec.resize(r, 1, 0);
  io.say(vec.len(r));
  let e = vec.new();
  vec.extend(e, [4, 6]);
  io.say(vec.len(e));
  io.say(vec.get(e, 1));
  0
};
export main;
""", 0, want_out="0\n1\n4\n-1\n1\n3\n5\n3\n3\n4\n4\n2\n3\n4\n1\n2\n1\n3\n2\n2\n3\n10\n30\n2\n5\n3\n3\n5\n3\n3\n3\n5\n2\n5\n4\n5\n7\n5\n3\n2\n0\n1\n3\n7\n1\n2\n6\n", run_it=True)

    check("array_ops_extra", """
let io = import("std/core/io");
let array = import("std/core/array");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<arr<int>> = [4, 7, 2, 2];
  let e<arr<int>> = [];
  io.say(array.get_or(a, 1, 0));
  io.say(array.get_or(a, 9, -1));
  io.say(option.unwrap(array.first_opt(a)));
  io.say(option.unwrap(array.last_opt(a)));
  io.say(array.is_empty(a));
  io.say(array.is_empty(e));
  io.say(option.is_none(array.first_opt(e)));
  io.say(option.is_none(array.last_opt(e)));
  array.reverse(a);
  io.say(a[0]);
  io.say(a[3]);
  array.swap(a, 0, 3);
  io.say(a[0]);
  io.say(a[3]);
  io.say(array.index_of(a, 7));
  io.say(array.last_index_of(a, 2));
  io.say(array.contains(a, 9));
  io.say(array.count(a, 2));
  io.say(array.min(a));
  io.say(array.max(a));
  io.say(array.sum(a));
  io.say(array.product(a));
  io.say(option.unwrap(array.find_opt(a, 7)));
  io.say(option.is_none(array.find_last_opt(a, 9)));
  let c<arr<int>> = array.copy(a);
  array.fill(c, 5);
  io.say(c[0]);
  io.say(a[0]);
  let j<arr<int>> = array.concat(a, [8, 9]);
  io.say(array.len(j));
  io.say(j[5]);
  let rv<arr<int>> = array.reversed(j);
  io.say(rv[0]);
  let uq<arr<int>> = array.unique([1, 3, 1, 2, 3]);
  io.say(array.len(uq));
  io.say(uq[2]);
  io.say(array.first(a));
  io.say(array.last(a));
  0
};
export main;
""", 0, want_out="7\n-1\n4\n2\n0\n1\n1\n1\n2\n4\n4\n2\n2\n3\n0\n2\n2\n7\n15\n112\n7\n1\n5\n4\n6\n9\n9\n3\n2\n4\n2\n", run_it=True)

    check("nullable_record_return", """
let io = import("std/core/io");
let mk = lmb (let x<int>)<record[a:int]?> {
  if x < 0 { return null };
  record[a: x]
};
let get = lmb (let r<record[a:int]?>)<int> {
  if r is null { return -1 };
  1
};
let main = lmb ()<int> {
  let ok<record[a:int]?> = mk(5);
  let no<record[a:int]?> = mk(-1);
  io.say(get(ok));
  io.say(get(no));
  io.say(ok is null);
  io.say(no is null);
  0
};
export main;
""", 0, want_out="1\n-1\n0\n1\n", run_it=True)

    check("bad_nullable_no_narrow", """
let bad = lmb (let r<record[a:int]?>)<int> {
  if r is null { 0 } else { 0 };
  r.a
};
let main = lmb ()<int> { bad(null) };
export main;
""", 1, want_err="field receiver (nullable)")

    check("panic_format_non_scalar", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.format("a{}b", [record[a: 1]]);
  0
};
export main;
""", 2, want_err="to_string: cannot convert value", run_it=True)

    check("panic_format_non_scalar_multi", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.format("{} {}", [1, record[a: 2]]);
  0
};
export main;
""", 2, want_err="to_string: cannot convert value", run_it=True)

    check("format_err_short", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.format("{}", []);
  0
};
export main;
""", 2, want_err="format: not enough arguments", run_it=True)

    check("format_err_extra", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.format("x", [1]);
  0
};
export main;
""", 2, want_err="format: too many arguments", run_it=True)

    check("format_err_brace", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.format("{", []);
  0
};
export main;
""", 2, want_err="format: unbalanced braces", run_it=True)

    check("string_replace_chars", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.replace_first("a-b-c", "-", "+"));
  io.say(string.replace_first("abc", "-", "+"));
  let cs<arr<str>> = string.chars("ab");
  io.say(string.join(cs, "|"));
  let bs<arr<int>> = string.bytes("AB");
  io.say(bs[0]);
  io.say(bs[1]);
  io.say(string.is_empty(""));
  io.say(string.is_empty("a"));
  0
};
export main;
""", 0, want_out="a+b-c\nabc\na|b\n65\n66\n1\n0\n", run_it=True)

    check("string_splitn", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  let a<arr<str>> = string.splitn("a:b:c", ":", 2);
  let b<arr<str>> = string.splitn("a:b:c", ":", 5);
  let c<arr<str>> = string.splitn("a:b:c", ":", 1);
  io.say(string.join(a, "|"));
  io.say(string.join(b, "|"));
  io.say(string.join(c, "|"));
  0
};
export main;
""", 0, want_out="a|b:c\na|b|c\na:b:c\n", run_it=True)

    check("string_split_at", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  let p<arr<str>> = string.split_at("hello", 2);
  io.say(p[0]);
  io.say(p[1]);
  0
};
export main;
""", 0, want_out="he\nllo\n", run_it=True)

    check("type_conversions_runtime", """
let io = import("std/core/io");
let typ = import("std/core/type");
let main = lmb ()<int> {
  io.say(typ.type_of(1));
  io.say(typ.type_of(1.5));
  io.say(typ.type_of("x"));
  io.say(typ.type_of([1]));
  io.say(typ.type_of(record[a: 1]));
  io.say(typ.type_of(null));
  io.say(typ.to_int(3.9));
  io.say(typ.to_int(-3.9));
  io.say(typ.to_float(3));
  0
};
export main;
""", 0, want_out="int\nfloat\nstr\narr\nrec\nnull\n3\n-3\n3\n", run_it=True)

    check("type_predicates", """
let io = import("std/core/io");
let typ = import("std/core/type");
let main = lmb ()<int> {
  io.say(typ.is_int(1));
  io.say(typ.is_int(1.0));
  io.say(typ.is_float(1.0));
  io.say(typ.is_str("x"));
  io.say(typ.is_arr([1]));
  io.say(typ.is_rec(record[a: 1]));
  io.say(typ.is_null(null));
  io.say(typ.is_function(lmb ()<int> { 1 }));
  io.say(typ.is_num(1));
  io.say(typ.is_num(1.0));
  io.say(typ.is_num("1"));
  io.say(typ.is_handle(1));
  0
};
export main;
""", 0, want_out="1\n0\n1\n1\n1\n1\n1\n1\n1\n1\n0\n0\n", run_it=True)

    check("string_char_classes", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.is_digit("123"));
  io.say(string.is_digit("12a"));
  io.say(string.is_alpha("AbZ"));
  io.say(string.is_alpha("A1"));
  io.say(string.is_alnum("A1z9"));
  io.say(string.is_alnum("A1-"));
  io.say(string.is_ascii("abc"));
  io.say(string.is_ascii("\\x80"));
  io.say(string.is_lower("abc"));
  io.say(string.is_lower("Abc"));
  io.say(string.is_upper("ABC"));
  io.say(string.is_upper("AbC"));
  io.say(string.is_whitespace(" \\t\\n"));
  io.say(string.is_whitespace(" x "));
  io.say(string.is_digit(""));
  0
};
export main;
""", 0, want_out="1\n0\n1\n0\n1\n0\n1\n0\n1\n0\n1\n0\n1\n0\n0\n", run_it=True)

    check("string_char_at", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.byte_at("AZ", 1));
  io.say(string.char_at("AZ", 0));
  0
};
export main;
""", 0, want_out="90\nA\n", run_it=True)

    check("string_reverse", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.reverse("abc"));
  io.say(string.reverse(""));
  0
};
export main;
""", 0, want_out="cba\n\n", run_it=True)

    check("string_trim_chars", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(string.trim_chars("xxheyxx", "x"));
  io.say(string.trim_start_chars("--a--", "-"));
  io.say(string.trim_end_chars("--a--", "-"));
  io.say(string.remove_prefix("foobar", "foo"));
  io.say(string.remove_suffix("foobar", "bar"));
  0
};
export main;
""", 0, want_out="hey\na--\n--a\nbar\nfoo\n", run_it=True)

    check("string_split_ws", """
let io = import("std/core/io");
let string = import("std/core/string");
let main = lmb ()<int> {
  let p<arr<str>> = string.split_whitespace("  a\tb  c ");
  io.say(string.join(p, "|"));
  let e<arr<str>> = string.split_whitespace("   ");
  io.say(string.join(e, "|"));
  0
};
export main;
""", 0, want_out="a|b|c\n\n", run_it=True)

    check("string_ops", """
let string = import("std/core/string");
let option = import("std/core/option");
let io = import("std/core/io");
let main = lmb ()<int> {
  let s<str> = string.format("x{}", [1]);
  let p<int> = string.find(s, "x", 0);
  let fo<Option<int>> = string.find_opt(s, "x", 0);
  let fn<Option<int>> = string.find_opt(s, "q", 0);
  io.say(option.unwrap(fo));
  io.say(option.is_none(fn));
  io.say(string.starts_with(s, "x"));
  io.say(string.ends_with(s, "1"));
  io.say(string.starts_with(s, "1"));
  io.say(string.ends_with(s, "x"));
  io.say(string.trim("  hi \t"));
  io.say(string.replace("a-b-c", "-", "+"));
  io.say(string.contains("a+b", "+"));
  io.say(string.contains("a+b", "q"));
  let rb<Option<int>> = string.rfind_opt("abcabc", "bc", 5);
  io.say(option.unwrap(rb));
  io.say(string.rfind("abcabc", "bc", 2));
  io.say(option.is_none(string.rfind_opt("abc", "z", 2)));
  io.say(string.repeat("ab", 3));
  io.say(option.unwrap(string.parse_int_opt("  -42 ")));
  io.say(option.unwrap(string.parse_float_opt(" 2.5 ")));
  io.say(option.is_none(string.parse_int_opt("9223372036854775808")));
  io.say(string.pad_left("7", 3, "0"));
  io.say(string.pad_right("a", 3, "."));
  io.say(option.unwrap(string.parse_int_opt("-9223372036854775808")));
  io.say(option.unwrap(string.parse_int_opt("9223372036854775807")));
  io.say(option.is_none(string.parse_int_opt("9223372036854775807x")));
  let cr<str> = string.character(13);
  let nl<str> = string.character(10);
  io.say(string.join(string.lines(string.join(["a", cr, nl, "b", nl], "")), "|"));
  io.say(string.join(string.lines(""), "|"));
  io.say(string.to_upper("Abc!"));
  io.say(string.to_lower("AbC!"));
  io.say(string.count("ababa", "aba"));
  io.say(string.count("aaa", "a"));
  io.say(string.count("", ""));
  io.say(string.trim_start("  hi "));
  io.say(string.trim_end("  hi "));
  let so<Option<arr<str>>> = string.split_once("a=b=c", "=");
  io.say(string.join(option.unwrap(so), "|"));
  io.say(option.is_none(string.split_once("abc", "=")));
  io.say(string.remove_prefix("foobar", "foo"));
  io.say(string.remove_suffix("foobar", "bar"));
  let parts<arr<str>> = string.split("a,b", ",");
  let n<int> = string.parse_int("42");
  let f<float> = string.parse_float("2.5");
  let c<str> = string.character(65);
  let code<int> = string.character_code(c);
  let sl<str> = string.slice(s, 0, 1);
  string.to_string(123);
  0
};
export main;
""", 0, want_out="0\n1\n1\n1\n0\n0\nhi\na+b+c\n1\n0\n4\n1\n1\nababab\n-42\n2.5\n1\n007\na..\n-9223372036854775808\n9223372036854775807\n1\na|b\n\nABC!\nabc!\n1\n3\n1\nhi \n  hi\na|b=c\n1\nbar\nfoo\n", run_it=True)

    check("bad_string_arg", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.find_opt("a", "b", "0");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_string_prefix", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.starts_with(1, "a");
  string.trim(2);
  string.replace("a", "b", 3);
  string.rfind_opt("a", "a", 1.0);
  string.repeat("a", "b");
  string.parse_int_opt(1);
  string.pad_left("a", 3, 1);
  string.lines(1);
  string.to_upper(1);
  string.count("a", 1);
  string.trim_start(1);
  string.split_once(1, "=");
  string.remove_prefix(1, "a");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_string_arg", """
let string = import("std/core/string");
let main = lmb ()<int> {
  string.character_code(1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("array_get_or", """
let io = import("std/core/io");
let array = import("std/core/array");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2, 3];
  let x<int> = array.get_or(a, 1, 0);
  let y<int> = array.get_or(a, 5, -1);
  let s<str> = "A";
  let z<int> = array.get_or(s, 0, 0);
  let fo<Option<int>> = array.first_opt(a);
  let lo<Option<int>> = array.last_opt(a);
  let e1<Option<int>> = array.first_opt(array.filled(0, 0));
  let so<Option<int>> = array.first_opt(s);
  io.say(x);
  io.say(y);
  io.say(z);
  io.say(option.unwrap(fo));
  io.say(option.unwrap(lo));
  io.say(option.is_none(e1));
  io.say(option.unwrap(so));
  io.say(array.is_empty(array.filled(0, 0)));
  io.say(array.is_empty(a));
  io.say(array.is_empty(""));
  io.say(array.is_empty("x"));
  let r<arr<int>> = [1, 2, 3];
  array.reverse(r);
  io.say(r[0]);
  io.say(r[2]);
  array.swap(r, 0, 2);
  io.say(r[0]);
  io.say(r[2]);
  array.fill(r, 9);
  io.say(r[0]);
  io.say(r[1]);
  io.say(r[2]);
  let w<arr<int>> = [4, 5, 4];
  io.say(array.index_of(w, 4));
  io.say(array.last_index_of(w, 4));
  io.say(array.contains(w, 5));
  io.say(array.contains(w, 7));
  io.say(array.count(w, 4));
  let wc<arr<int>> = array.copy(w);
  array.set_at(wc, 0, 8);
  io.say(w[0]);
  io.say(wc[0]);
  let srt<arr<int>> = [3, 1, 2];
  array.sort(srt);
  io.say(srt[0]);
  io.say(srt[1]);
  io.say(srt[2]);
  io.say(array.first(srt));
  io.say(array.last(srt));
  io.say(array.first("AZ"));
  io.say(array.last("AZ"));
  let mm<arr<int>> = [5, 2, 8];
  io.say(array.min(mm));
  io.say(array.max(mm));
  io.say(array.sum(mm));
  let fo2<Option<int>> = array.find_opt(mm, 8);
  let fn2<Option<int>> = array.find_opt(mm, 7);
  io.say(option.unwrap(fo2));
  io.say(option.is_none(fn2));
  io.say(option.unwrap(array.find_opt("AZ", 90)));
  let fl<arr<int>> = [4, 6, 4];
  io.say(option.unwrap(array.find_last_opt(fl, 4)));
  io.say(option.is_none(array.find_last_opt(fl, 9)));
  io.say(option.unwrap(array.find_last_opt("ABAB", 65)));
  let cc<arr<int>> = array.concat([1, 2], [3]);
  io.say(array.len(cc));
  io.say(cc[2]);
  0
};
export main;
""", 0, want_out="2\n-1\n65\n1\n3\n1\n65\n1\n0\n1\n0\n3\n1\n1\n3\n9\n9\n9\n0\n2\n1\n0\n2\n4\n8\n1\n2\n3\n1\n3\n65\n90\n2\n8\n15\n8\n1\n90\n4\n1\n65\n3\n3\n", run_it=True)

    check("bad_array_get_or", """
let array = import("std/core/array");
let main = lmb ()<int> {
  let a<arr<int>> = [1];
  let x<int> = array.get_or(a, 0, "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("array_ops", """
let array = import("std/core/array");
let typ = import("std/core/type");
let main = lmb () {
  let a<arr<int>> = array.filled(3, 0);
  let x<int> = array.at(a, 0);
  array.set_at(a, 0, 1);
  let b<arr<int>> = array.slice(a, 0, 2);
  let c<arr<int>> = array.grow(a, 5);
  let n<int> = array.len(a);
  let f<float> = typ.to_float(2);
  let q<int> = typ.to_int(2.9);
  0
};
export main;
""", 0)

    check("array_sorted", """
let io = import("std/core/io");
let array = import("std/core/array");
let main = lmb ()<int> {
  let a<arr<int>> = [3, 1, 2];
  let b<arr<int>> = array.sorted(a);
  let c<arr<int>> = array.reversed(a);
  io.say(a[0]);
  io.say(b[0]);
  io.say(b[2]);
  io.say(c[0]);
  io.say(c[2]);
  io.say(array.product(a));
  let uq<arr<int>> = array.unique([4, 7, 4]);
  io.say(array.len(uq));
  io.say(uq[1]);
  0
};
export main;
""", 0, want_out="3\n1\n3\n2\n3\n6\n2\n7\n", run_it=True)

    check("array_at_opt", """
let io = import("std/core/io");
let array = import("std/core/array");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<arr<int>> = [4, 5];
  let x<Option<int>> = array.at_opt(a, 1);
  let y<Option<int>> = array.at_opt(a, 3);
  let z<Option<int>> = array.at_opt("Z", 0);
  let neg<Option<int>> = array.at_opt(a, -1);
  io.say(option.unwrap_or(x, 0));
  io.say(option.is_none(y));
  io.say(option.unwrap(z));
  io.say(option.is_none(neg));
  0
};
export main;
""", 0, want_out="5\n1\n90\n1\n", run_it=True)

    check("bad_array_set", """
let array = import("std/core/array");
let main = lmb ()<int> {
  let a<arr<int>> = array.filled(3, 0);
  array.set_at(a, 0, "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_array_index", """
let array = import("std/core/array");
let main = lmb ()<int> {
  let a<arr<int>> = array.filled(3, 0);
  array.at(a, "x");
  0
};
export main;
""", 1, want_err="type mismatch")

    strict_ok = os.path.join(BUILD, "strict_ok.mud")
    with open(strict_ok, "w", encoding="utf-8") as f:
        f.write("let io = import(\"std/core/io\");\n"
                "let option = import(\"std/core/option\");\n"
                "let f = lmb (let x<str>)<Option<int>> {\n"
                "  if x == \"\" { option.none() } else { option.some(1) }\n"
                "};\n"
                "let g = lmb (let x<int,str>)<str> { x<str> };\n"
                "let h = lmb (let x<int>)<int,null> {\n"
                "  if x == 0 { null } else { x }\n"
                "};\n"
                "let main = lmb () {\n"
                "  let r<Option<int>> = f(\"\");\n"
                "  io.say(g(\"a\"));\n"
                "  let q = h(0);\n"
                "  io.say(option.is_none(r));\n"
                "  0\n"
                "};\n"
                "export main;\n")
    rc, out, err = run([nblc, "--strict", strict_ok, "-I", stage_root,
                        "-o", os.path.join(BUILD, "strict_ok.c")])
    if rc != 0:
        fails.append("v4/strict_ok: rc=%d err=%r" % (rc, err))
    else:
        print("PASS v4/strict_ok")
    strict_bad = os.path.join(BUILD, "strict_bad.mud")
    with open(strict_bad, "w", encoding="utf-8") as f:
        f.write("let f = lmb (let x) { x + 1 };\n"
                "let main = lmb () { f(\"s\"); 0 };\n"
                "export main;\n")
    rc, out, err = run([nblc, "--strict", strict_bad, "-I", stage_root,
                        "-o", os.path.join(BUILD, "strict_bad.c")])
    if rc == 0:
        fails.append("v4/strict_bad: expected failure")
    elif "type mismatch" not in err:
        fails.append("v4/strict_bad: err=%r" % (err,))
    else:
        print("PASS v4/strict_bad")

    check("option_ops", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.some(42);
  let b<Option<int>> = option.none();
  let x<int> = option.unwrap(a);
  let y<int> = option.unwrap_or(b, 7);
  if option.is_some(a) == 0 { return 1 };
  if option.is_none(b) == 0 { return 2 };
  io.say(x);
  io.say(y);
  0
};
export main;
""", 0, want_out="42\n7\n", run_it=True)

    check("bad_option_type", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.some("s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_option_unwrap", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<str>> = option.some("s");
  let x<int> = option.unwrap(a);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("read_byte_file", """
let io = import("std/core/io");
let fs = import("std/core/fs");
let main = lmb ()<int> {
  fs.write_file("build/tmp_bytes.txt", "AZ");
  let h<int> = io.open("build/tmp_bytes.txt", 0, 0);
  let hs<record[fd: int]> = io.stream(h);
  io.say(io.read_byte(hs));
  io.say(io.read_byte(hs));
  io.say(io.read_byte(hs));
  io.close(h);
  fs.remove_file("build/tmp_bytes.txt");
  0
};
export main;
""", 0, want_out="65\n90\nnull\n", run_it=True)

    check("read_byte_opt", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let o<Option<int>> = io.read_byte_opt(io.stdin);
  let n<int> = option.unwrap_or(o, 65);
  n
};
export main;
""", 0)

    strict_unres = os.path.join(BUILD, "strict_unres.mud")
    with open(strict_unres, "w", encoding="utf-8") as f:
        f.write("let f = lmb (let x) { x + 1 };\n"
                "let main = lmb ()<int> { 0 };\n"
                "export main, f;\n")
    rc, out, err = run([nblc, "--strict", strict_unres, "-I", stage_root,
                        "-c"])
    if rc == 0:
        fails.append("v4/strict_unres: expected failure")
    elif "unresolved type" not in err:
        fails.append("v4/strict_unres: err=%r" % (err,))
    else:
        print("PASS v4/strict_unres")

    strict_std = os.path.join(BUILD, "strict_std_gc.mud")
    with open(strict_std, "w", encoding="utf-8") as f:
        f.write("let gc = import(\"std/core/gc\");\n"
                "let main = lmb ()<int> { let c<int> = gc.collect(); 0 };\n"
                "export main;\n")
    rc, out, err = run([nblc, "--strict-std", strict_std, "-I",
                        stage_root, "-c"])
    if rc != 0:
        fails.append("v4/strict_std_gc: rc=%d err=%r" % (rc, err))
    else:
        print("PASS v4/strict_std_gc")

    strict_std_type = os.path.join(BUILD, "strict_std_type.mud")
    with open(strict_std_type, "w", encoding="utf-8") as f:
        f.write("let t = import(\"std/core/type\");\n"
                "let main = lmb ()<int> {\n"
                "  let s<str> = t.type_of(1);\n"
                "  let f<float> = t.to_float(1);\n"
                "  let i<int> = t.to_int(1.0);\n"
                "  0\n"
                "};\n"
                "export main;\n")
    rc, out, err = run([nblc, "--strict-std", strict_std_type, "-I",
                        stage_root, "-c"])
    if rc != 0:
        fails.append("v4/strict_std_type: rc=%d err=%r" % (rc, err))
    else:
        print("PASS v4/strict_std_type")

    strict_std_vec = os.path.join(BUILD, "strict_std_vec.mud")
    with open(strict_std_vec, "w", encoding="utf-8") as f:
        f.write("let io = import(\"std/core/io\");\n"
                "let fs = import(\"std/core/fs\");\n"
                "let string = import(\"std/core/string\");\n"
                "let gc = import(\"std/core/gc\");\n"
                "let array = import(\"std/core/array\");\n"
                "let rec = import(\"std/core/record\");\n"
                "let typ = import(\"std/core/type\");\n"
                "let vec = import(\"std/core/vec\");\n"
                "let map = import(\"std/core/map\");\n"
                "let option = import(\"std/core/option\");\n"
                "let main = lmb ()<int> { 0 };\n"
                "export main;\n")
    rc, out, err = run([nblc, "--strict-std", strict_std_vec, "-I",
                        stage_root, "-c"])
    if "/stage2/" in os.path.abspath(nblc).replace("\\", "/"):
        if rc != 0:
            fails.append("v4/strict_std_vec: rc=%d err=%r" % (rc, err))
        else:
            print("PASS v4/strict_std_vec")
    else:
        if rc != 1 or "std/core/vec" not in err or "unresolved" not in err:
            fails.append("v4/strict_std_vec: rc=%d err=%r" % (rc, err))
        else:
            print("PASS v4/strict_std_vec")

    check("match_ops", """
let main = lmb ()<int> {
  let s = match 2 [ 1: "a", _: "b" ];
  let n = match 1.5 [ 1: 1, _: 2 ];
  n
};
export main;
""", 0)

    check("bad_match_pattern", """
let main = lmb ()<int> {
  match 1 [ "x": 1, _: 0 ]
};
export main;
""", 1, want_err="type mismatch")

    check("option_return", """
let option = import("std/core/option");
let mk = lmb (let x<int>)<Option<int>> { option.some(x) };
let main = lmb ()<int> {
  let o<Option<int>> = mk(5);
  let v<int> = option.unwrap(o);
  0
};
export main;
""", 0)

    check("bad_option_return", """
let option = import("std/core/option");
let mk = lmb ()<Option<int>> { option.some("s") };
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="type mismatch")

    check("compare_ops", """
let main = lmb ()<int> {
  let a<int> = 1 == 1.0;
  let b<int> = "x" == "x";
  let s<str?> = "x";
  let c<int> = s == null;
  0
};
export main;
""", 0)

    check("bad_compare", """
let main = lmb ()<int> {
  let b<int> = 1 == "s";
  0
};
export main;
""", 1, want_err="compare")

    check("bad_field_receiver", """
let main = lmb ()<int> {
  let x<int> = 1;
  let y = x.foo;
  0
};
export main;
""", 1, want_err="field receiver")

    check("bad_field_assign_receiver", """
let main = lmb ()<int> {
  var x<int> = 1;
  x.foo = 2;
  0
};
export main;
""", 1, want_err="field receiver")

    check("logic_ops", """
let main = lmb ()<int> {
  let a<int> = 1 and 2;
  let b<int> = 0 or 3;
  let c<int> = not 0;
  0
};
export main;
""", 0)

    check("bad_logic", """
let main = lmb ()<int> {
  let a<int> = "s" and 1;
  0
};
export main;
""", 1, want_err="type mismatch")

    check("operators_runtime", """
let io = import("std/core/io");
let main = lmb ()<int> {
  io.say(1 < 2);
  io.say(1 <= 1.0);
  io.say(2.5 > 1);
  io.say(3 != 4);
  io.say("abc" == "abc");
  io.say("abc" != "abd");
  let a = [1, 2, 3];
  io.say(2 in a);
  io.say(4 in a);
  io.say(4 not in a);
  let n<str?> = null;
  io.say(n == null);
  let r<record[a:int]?> = null;
  let q<record[a:int]?> = record[a: 1];
  io.say(r is null);
  io.say(q is not null);
  io.say(q is null);
  io.say(0 and 1);
  io.say(2 and 3);
  io.say(2 or 0);
  0
};
export main;
""", 0, want_out="1\n1\n1\n1\n1\n1\n1\n0\n1\n1\n1\n1\n0\n0\n1\n1\n", run_it=True)

    check("in_ops", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  let b<int> = 1 in a;
  let c<int> = 3 not in a;
  0
};
export main;
""", 0)

    check("bad_in_ops", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  let b<int> = "s" in a;
  0
};
export main;
""", 1, want_err="type mismatch")

    check("match_neg_literal", """
let io = import("std/core/io");
let main = lmb ()<int> {
  let a = match -1 [ -1: "neg", _: "no" ];
  let b = match 1.5 [ -1.5: "nf", _: "ok" ];
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="neg\nok\n", run_it=True)

    check("match_scalars_runtime", """
let io = import("std/core/io");
let main = lmb ()<int> {
  io.say(match 1 [ 1: "int", _: "x" ]);
  io.say(match 2.5 [ 2.5: "flt", _: "x" ]);
  io.say(match "a" [ "a": "str", _: "x" ]);
  io.say(match null [ null: "null", _: "x" ]);
  io.say(match 3 [ 1: "int", _: "wild" ]);
  0
};
export main;
""", 0, want_out="int\nflt\nstr\nnull\nwild\n", run_it=True)

    check("nested_annot", """
let option = import("std/core/option");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let ov<Option<vec<int>>> = option.some(vec.new());
  let arr<arr<Option<int>>> = [option.some(1)];
  let mk = lmb ()<Option<vec<int>>> { option.some(vec.new()) };
  let z<Option<vec<int>>> = mk();
  0
};
export main;
""", 0)

    strict_std_ar = os.path.join(BUILD, "strict_std_array_record.mud")
    with open(strict_std_ar, "w", encoding="utf-8") as f:
        f.write("let array = import(\"std/core/array\");\n"
                "let rec = import(\"std/core/record\");\n"
                "let main = lmb ()<int> {\n"
                "  let a<arr<int>> = array.filled(2, 0);\n"
                "  let n<int> = array.len(a);\n"
                "  let r = record[x: 1];\n"
                "  let k<arr<str>> = rec.keys(r);\n"
                "  let h<int> = rec.has_field(r, \"x\");\n"
                "  0\n"
                "};\n"
                "export main;\n")
    rc, out, err = run([nblc, "--strict-std", strict_std_ar, "-I",
                        stage_root, "-c"])
    if rc != 0:
        fails.append("v4/strict_std_array_record: rc=%d err=%r" % (rc, err))
    else:
        print("PASS v4/strict_std_array_record")

    check("gc_closures", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let string = import("std/core/string");
let make = lmb (let base) {
  lmb (let i) { string.format("{}:{}", [base, i]) }
};
let main = lmb ()<int> {
  gc.enable();
  gc.limit(2048);
  var i = 0;
  var last = "";
  while i < 200 {
    let f = make(i);
    last = f(i);
    i = i + 1
  };
  io.say(last);
  0
};
export main;
""", 0, want_out="199:199\n", run_it=True)

    check("option_map", """
let io = import("std/core/io");
let option = import("std/core/option");
let string = import("std/core/string");
let main = lmb ()<int> {
  let a<Option<int>> = option.some(2);
  let b<Option<str>> = option.map(a, lmb(let x<int>)<str> { string.format("v{}", [x]) });
  let c<Option<str>> = option.map(option.none(), lmb(let x<int>)<str> { string.format("v{}", [x]) });
  io.say(option.unwrap_or(b, "none"));
  io.say(option.unwrap_or(c, "none"));
  let d<int> = option.unwrap_or(option.map(option.some(3), lmb(let x<int>)<int> { x + 1 }), 0);
  io.say(d);
  0
};
export main;
""", 0, want_out="v2\nnone\n4\n", run_it=True)

    check("bad_option_map", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.some(2);
  let b<Option<str>> = option.map(a, lmb(let x<str>)<str> { x });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_filter_expect", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.some(4);
  let b<Option<int>> = option.filter(a, lmb(let x<int>)<int> { x % 2 });
  let c<Option<int>> = option.filter(option.some(3), lmb(let x<int>)<int> { x % 2 });
  io.say(option.unwrap_or(b, -1));
  io.say(option.unwrap(c));
  let d<int> = option.expect(option.some(9), "no");
  io.say(d);
  0
};
export main;
""", 0, want_out="-1\n3\n9\n", run_it=True)

    check("bad_option_filter", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let b<Option<int>> = option.filter(option.some(4), lmb(let x<int>)<str> { "x" });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_option_expect", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let d<int> = option.expect(option.some(9), 1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_and_then", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.some(2);
  let b<Option<str>> = option.and_then(a, lmb(let x<int>)<Option<str>> {
    option.some("ok")
  });
  let c<Option<str>> = option.and_then(option.none(), lmb(let x<int>)<Option<str>> {
    option.some("no")
  });
  io.say(option.unwrap_or(b, "-"));
  io.say(option.unwrap_or(c, "none"));
  0
};
export main;
""", 0, want_out="ok\nnone\n", run_it=True)

    check("bad_option_and_then", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let b<Option<str>> = option.and_then(option.some(2), lmb(let x<int>)<str> { "x" });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_or_else", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.or_else(option.some(1), lmb ()<Option<int>> { option.some(2) });
  let b<Option<int>> = option.or_else(option.none(), lmb ()<Option<int>> { option.some(3) });
  io.say(option.unwrap(a));
  io.say(option.unwrap(b));
  0
};
export main;
""", 0, want_out="1\n3\n", run_it=True)

    check("bad_option_or_else", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.or_else(option.none(), lmb ()<int> { 2 });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_flatten_or", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.or_with(option.none(), option.some(5));
  let b<Option<Option<int>>> = option.some(option.some(6));
  let c<Option<int>> = option.flatten(b);
  let d<Option<int>> = option.flatten(option.some(option.none()));
  let e<int> = option.unwrap_or_else(option.none(), lmb () { 7 });
  let f<int> = option.unwrap_or_else(option.some(8), lmb () { 9 });
  io.say(option.unwrap(a));
  io.say(option.unwrap(c));
  io.say(option.is_none(d));
  io.say(e);
  io.say(f);
  0
};
export main;
""", 0, want_out="5\n6\n1\n7\n8\n", run_it=True)

    check("option_map_or", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<int> = option.map_or(option.some(3), 0, lmb (let x<int>)<int> { x + 1 });
  let b<int> = option.map_or(option.none(), 9, lmb (let x<int>)<int> { x + 1 });
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="4\n9\n", run_it=True)

    check("bad_option_map_or", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<int> = option.map_or(option.some(3), "s", lmb (let x<int>)<int> { x + 1 });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_zip", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.zip(option.some(2), option.some(3),
                                   lmb (let x<int>, let y<int>)<int> { x + y });
  let b<Option<int>> = option.zip(option.some(2), option.none(),
                                   lmb (let x<int>, let y<int>)<int> { x + y });
  io.say(option.unwrap(a));
  io.say(option.is_none(b));
  0
};
export main;
""", 0, want_out="5\n1\n", run_it=True)

    check("bad_option_zip", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.zip(option.some(2), option.some("s"),
                                   lmb (let x<int>, let y<int>)<int> { x + y });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_xor", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.xor(option.some(1), option.none());
  let b<Option<int>> = option.xor(option.none(), option.some(2));
  let c<Option<int>> = option.xor(option.some(1), option.some(2));
  let d<Option<int>> = option.xor(option.none(), option.none());
  io.say(option.unwrap(a));
  io.say(option.unwrap(b));
  io.say(option.is_none(c));
  io.say(option.is_none(d));
  0
};
export main;
""", 0, want_out="1\n2\n1\n1\n", run_it=True)

    check("bad_option_xor", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.xor(option.some(1), option.some("s"));
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_map_or_else", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<int> = option.map_or_else(option.some(3), lmb ()<int> { 0 },
                                  lmb (let x<int>)<int> { x + 1 });
  let b<int> = option.map_or_else(option.none(), lmb ()<int> { 9 },
                                  lmb (let x<int>)<int> { x + 1 });
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="4\n9\n", run_it=True)

    check("bad_option_map_or_else", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<int> = option.map_or_else(option.some(3), lmb ()<str> { "s" },
                                  lmb (let x<int>)<int> { x + 1 });
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_contains", """
let io = import("std/core/io");
let option = import("std/core/option");
let main = lmb ()<int> {
  io.say(option.contains(option.some(3), 3));
  io.say(option.contains(option.some(3), 2));
  io.say(option.contains(option.none(), 0));
  0
};
export main;
""", 0, want_out="1\n0\n0\n", run_it=True)

    check("bad_option_contains", """
let option = import("std/core/option");
let main = lmb ()<int> {
  option.contains(option.some(3), "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("option_to_array", """
let io = import("std/core/io");
let array = import("std/core/array");
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<arr<int>> = option.to_array(option.some(3));
  let b<arr<int>> = option.to_array(option.none());
  io.say(array.len(a));
  io.say(a[0]);
  io.say(array.len(b));
  0
};
export main;
""", 0, want_out="1\n3\n0\n", run_it=True)

    check("bad_option_flatten", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let c<Option<int>> = option.flatten(option.some(5));
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_option_or", """
let option = import("std/core/option");
let main = lmb ()<int> {
  let a<Option<int>> = option.or_with(option.some(1), option.some("s"));
  0
};
export main;
""", 1, want_err="type mismatch")

    check("gc_handles", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let stdlib = import("std/c/stdlib");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(2048);
  var i = 0;
  while i < 50 {
    let p = stdlib.malloc(32);
    stdlib.free(p);
    i = i + 1
  };
  io.say("ok");
  0
};
export main;
""", 0, want_out="ok\n", run_it=True)

    check("gc_containers", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let map = import("std/core/map");
let vec = import("std/core/vec");
let string = import("std/core/string");
let option = import("std/core/option");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(2048);
  var i = 0;
  var total = 0;
  var last = "";
  while i < 100 {
    let m = map.new();
    map.put(m, "a", i);
    if map.has(m, "a") == 0 { total = total + 1 };
    let v = vec.new();
    vec.push(v, string.format("{}", [i]));
    let s<str> = vec.get(v, 0);
    last = s;
    let o<Option<int>> = option.some(i);
    total = total + option.unwrap(o);
    i = i + 1
  };
  io.say(last);
  io.say(total);
  0
};
export main;
""", 0, want_out="99\n4950\n", run_it=True)

    check("flow_ops", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  if (1) {
    for let x in a {
      let y<int> = x;
    }
  };
  for let c in "ab" {
    let y<int> = c;
  };
  while (0) {
  };
  0
};
export main;
""", 0)

    check("bad_if_cond", """
let main = lmb ()<int> {
  if ("x") { };
  0
};
export main;
""", 1, want_err="type mismatch")

    check("for_annot", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  for let x<int> in a {
    let y<int> = x;
  };
  0
};
export main;
""", 0)

    check("bad_for_annot", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  for let x<str> in a {
  };
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_for_iter", """
let main = lmb ()<int> {
  for let x in 1 { };
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_arity", """
let main = lmb ()<int> {
  let f = lmb (let a, let b)<int> { a + b };
  f(1);
  0
};
export main;
""", 1, want_err="arity")

    check("bad_call_nonfn", """
let main = lmb ()<int> {
  let x<int> = 1;
  x(1);
  0
};
export main;
""", 1, want_err="not a function")

    check("bad_assign_annot", """
let main = lmb ()<int> {
  var x<int> = 1;
  x = "s";
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_return_annot", """
let main = lmb ()<int> {
  return "s";
  0
};
export main;
""", 1, want_err="type mismatch")

    check("index_ops", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  let x<int> = a[0];
  a[1] = 3;
  let s<str> = "ab";
  let c<int> = s[0];
  0
};
export main;
""", 0)

    check("bad_index_assign", """
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2];
  a[0] = "s";
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_index_key", """
let main = lmb ()<int> {
  let a<arr<int>> = [1];
  a["x"];
  0
};
export main;
""", 1, want_err="type mismatch")

    check("record_assign_ops", """
let main = lmb ()<int> {
  let r = record[x: 1, y: "ok"];
  r.x = 2;
  let v<int> = r.x;
  0
};
export main;
""", 0)

    check("bad_record_assign", """
let main = lmb ()<int> {
  let r = record[x: 1];
  r.x = "s";
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_record_unknown_dot", """
let main = lmb ()<int> {
  let r = record[x: 1];
  r.nope;
  0
};
export main;
""", 1, want_err="no field")

    check("record_ops", """
let rec = import("std/core/record");
let main = lmb () {
  let r<record[x: int, y: str]> = record[x: 1, y: "ok"];
  let a<int> = rec.field(r, "x");
  let ok<str> = rec.field(r, "y");
  rec.set_field(r, "x", 2);
  rec.has_field(r, "x");
  0
};
export main;
""", 0)

    check("record_ops_runtime", """
let io = import("std/core/io");
let array = import("std/core/array");
let string = import("std/core/string");
let rec = import("std/core/record");
let main = lmb ()<int> {
  let r<record[x: int, y: str]> = record[x: 1, y: "ok"];
  io.say(rec.field(r, "x"));
  rec.set_field(r, "x", 2);
  io.say(rec.field(r, "x"));
  io.say(rec.field(r, "y"));
  io.say(rec.has_field(r, "y"));
  io.say(rec.has_field(r, "z"));
  let ks<arr<str>> = rec.keys(r);
  io.say(array.len(ks));
  io.say(string.join(ks, ","));
  0
};
export main;
""", 0, want_out="1\n2\nok\n1\n0\n2\nx,y\n", run_it=True)

    check("bad_record_field", """
let rec = import("std/core/record");
let main = lmb () {
  let r<record[x: int]> = record[x: 1];
  rec.set_field(r, "x", "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_record_unknown", """
let rec = import("std/core/record");
let main = lmb () {
  let r<record[x: int]> = record[x: 1];
  rec.field(r, "nope");
  0
};
export main;
""", 1, want_err="no field")

    check("map_annot", """
let map = import("std/core/map");
let main = lmb () {
  let m<map<str,int>> = map.new();
  map.put(m, "a", 1);
  let v<int> = map.get(m, "a");
  map.put(m, "b", 2)
};
export main;
""", 0)

    check("map_get_opt", """
let io = import("std/core/io");
let map = import("std/core/map");
let option = import("std/core/option");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  map.put(m, "a", 1);
  let x<Option<int>> = map.get_opt(m, "a");
  let y<Option<int>> = map.get_opt(m, "b");
  io.say(option.unwrap_or(x, 0));
  io.say(option.unwrap_or(y, -1));
  0
};
export main;
""", 0, want_out="1\n-1\n", run_it=True)

    check("bad_map_get_opt", """
let map = import("std/core/map");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  let y<Option<int>> = map.get_opt(m, 1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("vec_get_or", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let option = import("std/core/option");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 5);
  let a<int> = vec.get_or(v, 0, -1);
  let b<int> = vec.get_or(v, 3, -2);
  let c<int> = vec.get_or(v, -1, 9);
  let fo<Option<int>> = vec.first_opt(v);
  let lo<Option<int>> = vec.last_opt(v);
  let empty<vec<int>> = vec.new();
  let eo<Option<int>> = vec.first_opt(empty);
  io.say(a);
  io.say(b);
  io.say(c);
  io.say(option.unwrap(fo));
  io.say(option.unwrap(lo));
  io.say(option.is_none(eo));
  io.say(vec.is_empty(v));
  vec.clear(v);
  io.say(vec.is_empty(v));
  vec.push(v, 7);
  io.say(vec.get(v, 0));
  let v2<vec<int>> = vec.new();
  vec.extend(v2, [1, 2, 3]);
  io.say(vec.len(v2));
  io.say(vec.get(v2, 2));
  0
};
export main;
""", 0, want_out="5\n-2\n9\n5\n5\n1\n0\n1\n7\n3\n3\n", run_it=True)

    check("bad_vec_get_or", """
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  let b<int> = vec.get_or(v, 0, "s");
  vec.extend(v, 1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("gc_vec_ops", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(512);
  let v<vec<int>> = vec.new();
  var i = 0;
  while i < 40 {
    vec.push(v, (i * 7) % 11);
    i = i + 1
  };
  vec.sort(v);
  vec.reverse(v);
  vec.insert_at(v, 0, 99);
  let old<int> = vec.remove_at(v, 1);
  vec.swap(v, 0, vec.len(v) - 1);
  io.say(old);
  io.say(vec.len(v));
  io.say(vec.get(v, 0));
  0
};
export main;
""", 0, want_out="10\n40\n0\n", run_it=True)

    check("gc_map_ops", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let map = import("std/core/map");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(512);
  var ok = 1;
  var n = 0;
  while n < 20 {
    let a<map<str, int>> = map.new();
    let b<map<str, int>> = map.new();
    var i = 0;
    while i < 12 {
      map.put(a, "k", i);
      i = i + 1
    };
    map.put_if_absent(a, "k", 99);
    map.put_if_absent(b, "x", 7);
    map.extend(a, b);
    if map.get(a, "k") != 11 { ok = 0 };
    if map.get(a, "x") != 7 { ok = 0 };
    n = n + 1
  };
  io.say(ok);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

    check("gc_array_ops", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let array = import("std/core/array");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(512);
  var n = 0;
  while n < 20 {
    let a<arr<int>> = [5, 1, 4, 2, 3];
    array.sort(a);
    array.reverse(a);
    array.swap(a, 0, 4);
    let c<arr<int>> = array.copy(a);
    array.fill(c, 7);
    let j<arr<int>> = array.concat(a, c);
    let srt2<arr<int>> = array.sorted(j);
    let rev2<arr<int>> = array.reversed(j);
    let uq2<arr<int>> = array.unique(j);
    if array.min(a) == 1 and array.max(a) == 5 and array.sum(a) == 15 and array.len(j) == 10 and srt2[0] == 1 and rev2[0] == 7 and array.len(uq2) == 6 { n = n + 1 } else { n = n + 100 }
  };
  io.say(n);
  0
};
export main;
""", 0, want_out="20\n", run_it=True)

    check("gc_new_apis", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let vec = import("std/core/vec");
let map = import("std/core/map");
let string = import("std/core/string");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(512);
  let v<vec<int>> = vec.new();
  var i = 0;
  while i < 20 {
    vec.push(v, 20 - i);
    i = i + 1
  };
  let s<vec<int>> = vec.sorted(v);
  vec.resize(s, 3, 0);
  vec.fill(s, 5);
  let a<map<str, int>> = map.new();
  let b<map<str, int>> = map.new();
  map.put(b, "k", 1);
  map.extend(a, b);
  let t<str> = string.trim_chars(string.reverse("xxabcxx"), "x");
  let p<arr<str>> = string.split_at(t, 1);
  let sc<vec<int>> = vec.clone(s);
  let vv<vec<int>> = vec.new();
  vec.push(vv, 9);
  let vc<vec<int>> = vec.concat(sc, vv);
  let mc<map<str, int>> = map.clone(a);
  map.put(mc, "z", 2);
  io.say(p[0]);
  io.say(p[1]);
  io.say(map.get(a, "k"));
  io.say(vec.len(vc));
  io.say(map.len(mc));
  0
};
export main;
""", 0, want_out="c\nba\n1\n4\n2\n", run_it=True)

    check("gc_map_grow", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let map = import("std/core/map");
let string = import("std/core/string");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(512);
  let m<map<str,int>> = map.new();
  var i = 0;
  while i < 100 {
    map.put(m, string.format("k{}", [i]), i);
    i = i + 1
  };
  io.say(map.len(m));
  io.say(map.get_or(m, "k99", -1));
  0
};
export main;
""", 0, want_out="100\n99\n", run_it=True)

    check("gc_vec_grow", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  gc.enable();
  gc.limit(512);
  let v<vec<int>> = vec.new();
  var i = 0;
  var sum = 0;
  while i < 200 {
    vec.push(v, i);
    sum = sum + vec.get(v, i);
    i = i + 1
  };
  io.say(vec.len(v));
  io.say(sum);
  0
};
export main;
""", 0, want_out="200\n19900\n", run_it=True)

    check("vec_reverse", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.push(v, 3);
  vec.push(v, 4);
  vec.reverse(v);
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 1));
  io.say(vec.get(v, 2));
  io.say(vec.get(v, 3));
  let e<vec<int>> = vec.new();
  vec.reverse(e);
  io.say(vec.len(e));
  0
};
export main;
""", 0, want_out="4\n3\n2\n1\n0\n", run_it=True)

    check("vec_unique", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 4);
  vec.push(v, 7);
  vec.push(v, 4);
  let u<vec<int>> = vec.unique(v);
  io.say(vec.len(u));
  io.say(vec.get(u, 0));
  io.say(vec.get(u, 1));
  0
};
export main;
""", 0, want_out="2\n4\n7\n", run_it=True)

    check("vec_concat", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let a<vec<int>> = vec.new();
  let b<vec<int>> = vec.new();
  vec.push(a, 1);
  vec.push(b, 2);
  let c<vec<int>> = vec.concat(a, b);
  io.say(vec.len(a));
  io.say(vec.len(c));
  io.say(vec.get(c, 1));
  0
};
export main;
""", 0, want_out="1\n2\n2\n", run_it=True)

    check("vec_clone", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  let c<vec<int>> = vec.clone(v);
  vec.push(c, 2);
  io.say(vec.len(v));
  io.say(vec.len(c));
  0
};
export main;
""", 0, want_out="1\n2\n", run_it=True)

    check("vec_sum", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.push(v, 3);
  let s<int> = vec.sum(v);
  io.say(s);
  let f<vec<float>> = vec.new();
  vec.push(f, 1.5);
  vec.push(f, 2.5);
  io.say(vec.sum(f));
  0
};
export main;
""", 0, want_out="6\n4\n", run_it=True)

    check("vec_product", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 2);
  vec.push(v, 3);
  vec.push(v, 4);
  io.say(vec.product(v));
  let e<vec<int>> = vec.new();
  io.say(vec.product(e));
  io.say(vec.sum(e));
  0
};
export main;
""", 0, want_out="24\n1\n0\n", run_it=True)

    check("vec_find_opt", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let option = import("std/core/option");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 4);
  vec.push(v, 7);
  vec.push(v, 4);
  let a<Option<int>> = vec.find_opt(v, 4);
  let b<Option<int>> = vec.find_last_opt(v, 4);
  let c<Option<int>> = vec.find_opt(v, 9);
  io.say(option.unwrap(a));
  io.say(option.unwrap(b));
  io.say(option.is_none(c));
  0
};
export main;
""", 0, want_out="4\n4\n1\n", run_it=True)

    check("vec_slice", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.push(v, 3);
  let s<vec<int>> = vec.slice(v, 1, 3);
  io.say(vec.len(s));
  io.say(vec.get(s, 0));
  io.say(vec.get(s, 1));
  0
};
export main;
""", 0, want_out="2\n2\n3\n", run_it=True)

    check("vec_minmax", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 3);
  vec.push(v, 1);
  vec.push(v, 2);
  io.say(vec.min(v));
  io.say(vec.max(v));
  0
};
export main;
""", 0, want_out="1\n3\n", run_it=True)

    check("vec_ends", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 4);
  vec.push(v, 5);
  io.say(vec.first(v));
  io.say(vec.last(v));
  0
};
export main;
""", 0, want_out="4\n5\n", run_it=True)

    check("vec_resize", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.resize(v, 4, 9);
  io.say(vec.len(v));
  io.say(vec.get(v, 3));
  vec.resize(v, 1, 0);
  io.say(vec.len(v));
  io.say(vec.get(v, 0));
  0
};
export main;
""", 0, want_out="4\n9\n1\n1\n", run_it=True)

    check("vec_sorted", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 3);
  vec.push(v, 1);
  vec.push(v, 2);
  let s<vec<int>> = vec.sorted(v);
  io.say(vec.get(v, 0));
  io.say(vec.get(s, 0));
  io.say(vec.get(s, 2));
  0
};
export main;
""", 0, want_out="3\n1\n3\n", run_it=True)

    check("vec_fill", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.push(v, 3);
  vec.fill(v, 7);
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 2));
  0
};
export main;
""", 0, want_out="7\n7\n", run_it=True)

    check("vec_sort", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 3);
  vec.push(v, 1);
  vec.push(v, 2);
  vec.sort(v);
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 1));
  io.say(vec.get(v, 2));
  0
};
export main;
""", 0, want_out="1\n2\n3\n", run_it=True)

    check("vec_insert_at", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 3);
  vec.insert_at(v, 1, 2);
  vec.insert_at(v, 3, 4);
  io.say(vec.len(v));
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 1));
  io.say(vec.get(v, 2));
  io.say(vec.get(v, 3));
  0
};
export main;
""", 0, want_out="4\n1\n2\n3\n4\n", run_it=True)

    check("vec_last_index", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 4);
  vec.push(v, 2);
  vec.push(v, 4);
  io.say(vec.last_index_of(v, 4));
  io.say(vec.last_index_of(v, 2));
  io.say(vec.last_index_of(v, 9));
  0
};
export main;
""", 0, want_out="2\n1\n-1\n", run_it=True)

    check("vec_swap", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.swap(v, 0, 1);
  io.say(vec.get(v, 0));
  io.say(vec.get(v, 1));
  0
};
export main;
""", 0, want_out="2\n1\n", run_it=True)

    check("vec_remove_at", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.push(v, 3);
  let old<int> = vec.remove_at(v, 1);
  io.say(old);
  io.say(vec.len(v));
  io.say(vec.get(v, 1));
  0
};
export main;
""", 0, want_out="2\n2\n3\n", run_it=True)

    check("vec_index_count", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 4);
  vec.push(v, 2);
  vec.push(v, 4);
  io.say(vec.index_of(v, 2));
  io.say(vec.index_of(v, 9));
  io.say(vec.count(v, 4));
  io.say(vec.count(v, 9));
  0
};
export main;
""", 0, want_out="1\n-1\n2\n0\n", run_it=True)

    check("vec_contains", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  io.say(vec.contains(v, 2));
  io.say(vec.contains(v, 3));
  let e<vec<int>> = vec.new();
  io.say(vec.contains(e, 0));
  0
};
export main;
""", 0, want_out="1\n0\n0\n", run_it=True)

    check("map_put_if_absent", """
let io = import("std/core/io");
let map = import("std/core/map");
let main = lmb ()<int> {
  let m<map<str, int>> = map.new();
  io.say(map.put_if_absent(m, "a", 1));
  io.say(map.put_if_absent(m, "a", 2));
  io.say(map.get(m, "a"));
  0
};
export main;
""", 0, want_out="1\n0\n1\n", run_it=True)

    check("map_clone", """
let io = import("std/core/io");
let map = import("std/core/map");
let main = lmb ()<int> {
  let a<map<str, int>> = map.new();
  map.put(a, "x", 1);
  let b<map<str, int>> = map.clone(a);
  map.put(b, "x", 2);
  map.put(b, "y", 3);
  io.say(map.get(a, "x"));
  io.say(map.len(a));
  io.say(map.get(b, "y"));
  0
};
export main;
""", 0, want_out="1\n1\n3\n", run_it=True)

    check("map_extend", """
let io = import("std/core/io");
let map = import("std/core/map");
let main = lmb ()<int> {
  let a<map<str, int>> = map.new();
  let b<map<str, int>> = map.new();
  map.put(a, "x", 1);
  map.put(b, "x", 2);
  map.put(b, "y", 3);
  map.extend(a, b);
  io.say(map.get(a, "x"));
  io.say(map.get(a, "y"));
  io.say(map.len(a));
  0
};
export main;
""", 0, want_out="2\n3\n2\n", run_it=True)

    check("map_clear_reuse", """
let io = import("std/core/io");
let map = import("std/core/map");
let string = import("std/core/string");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  var i = 0;
  while i < 12 {
    map.put(m, string.format("k{}", [i]), i);
    i = i + 1
  };
  map.clear(m);
  var j = 0;
  while j < 12 {
    map.put(m, string.format("k{}", [j]), j + 10);
    j = j + 1
  };
  io.say(map.len(m));
  io.say(map.get_or(m, "k11", 0));
  io.say(map.has(m, "k0"));
  0
};
export main;
""", 0, want_out="12\n21\n1\n", run_it=True)

    check("map_get_or", """
let io = import("std/core/io");
let map = import("std/core/map");
let array = import("std/core/array");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  map.put(m, "a", 4);
  let x<int> = map.get_or(m, "a", 0);
  let y<int> = map.get_or(m, "b", -1);
  io.say(x);
  io.say(y);
  io.say(map.is_empty(m));
  let vals<arr<int>> = map.values(m);
  io.say(array.len(vals));
  io.say(vals[0]);
  map.clear(m);
  io.say(map.is_empty(m));
  0
};
export main;
""", 0, want_out="4\n-1\n0\n1\n4\n1\n", run_it=True)

    check("bad_map_get_or", """
let map = import("std/core/map");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  let y<int> = map.get_or(m, "a", "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("map_remove_opt", """
let io = import("std/core/io");
let map = import("std/core/map");
let option = import("std/core/option");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  map.put(m, "a", 8);
  let a<Option<int>> = map.remove_opt(m, "a");
  let b<Option<int>> = map.remove_opt(m, "a");
  io.say(option.unwrap_or(a, 0));
  io.say(option.is_none(b));
  io.say(map.len(m));
  0
};
export main;
""", 0, want_out="8\n1\n0\n", run_it=True)

    check("bad_map_val", """
let map = import("std/core/map");
let main = lmb () {
  let m<map<str,int>> = map.new();
  map.put(m, "a", "s");
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_map_key", """
let map = import("std/core/map");
let main = lmb () {
  let m<map<str,int>> = map.new();
  map.get(m, 1);
  0
};
export main;
""", 1, want_err="type mismatch")

    check("bad_map_annot", """
let main = lmb () {
  let m<map<str,int>> = record[x: 1];
  0
};
export main;
""", 1, want_err="type mismatch")

    check("nullable", """
let main = lmb () {
  let s<str?> = null;
  let t<str?> = "ok";
  let u = s;
  0
};
export main;
""", 0)

    check("bad_nullable", """
let main = lmb () { let x<int?> = null; 0 };
export main;
""", 1, want_err="only reference types")

    check("gc", """
let io = import("std/core/io");
let string = import("std/core/string");
let gc = import("std/core/gc");
let rec = import("std/core/record");
let array = import("std/core/array");
let main = lmb () {
  gc.enable();
  gc.limit(100000);
  let keep = string.format("keep {}", [123]);
  let r = record[a: 1, b: 2];
  let ks = rec.keys(r);
  gc.collect();
  io.say(keep);
  io.say(array.len(ks));
  var i = 0;
  while i < 20000 {
    let tmp = string.format("x{}", [i]);
    i = i + 1
  };
  io.say(gc.collect() > 0);
  io.say(gc.live() < 100000);
  0
};
export main;
""", 0, want_out="keep 123\n2\n1\n1\n", run_it=True)

    lib_src = os.path.join(BUILD, "libmod.mud")
    with open(lib_src, "w", encoding="utf-8") as f:
        f.write("let gc = import(\"std/core/gc\");\n"
                "let array = import(\"std/core/array\");\n"
                "let add = lmb(let a<int,float>, let b<int,float>)<int,float> { a + b };\nlet inc = lmb(let x<int>)<int> { x + 1 };\nlet greet = lmb(let s<str>)<str> { s };\nlet echo = lmb(let h<handle>)<handle> { h };\n"
                "let gc_count = lmb()<int> { gc.enable(); let a = array.filled(16, 0); gc.collect(); gc.count() };\n"
                "export add, inc, greet, echo, gc_count;\n")
    lib_out = os.path.join(BUILD, "libmod.a")
    rc, out, err = run([sys.executable, os.path.join(ROOT, "build.py"),
                        lib_src, "--nblc", nblc, "--static-lib", "-o", lib_out])
    if rc != 0:
        fails.append("static_lib: build failed: " + err)
    else:
        two_src = os.path.join(BUILD, "libtwo.mud")
        with open(two_src, "w", encoding="utf-8") as f:
            f.write("let dbl = lmb(let x<int>)<int> { x * 2 };\nexport dbl;\n")
        two_out = os.path.join(BUILD, "libtwo.a")
        rc2, out2, err2 = run([sys.executable, os.path.join(ROOT, "build.py"),
                               two_src, "--nblc", nblc, "--static-lib", "-o", two_out])
        if rc2 != 0:
            fails.append("static_lib: second lib build failed: " + err2)
        hdr = os.path.join(BUILD, "libmod.h")
        caller = os.path.join(BUILD, "libcaller.c")
        with open(caller, "w", encoding="utf-8") as f:
            f.write('#include <stdio.h>\n#include <string.h>\n#include <stdlib.h>\n#include "libmod.h"\n#include "libtwo.h"\n'
                    'int main(int argc,char**argv){NbVal a[2];NbVal r;'
                    'nb_startup(argc,argv);nb_gc_set_stack_base(&argc);nb_lib_libmod_init();nb_lib_libtwo_init();'
                    'if(nb_lib_libtwo_typed_dbl(3)!=6)return 8;'
                    'a[0]=nb_int(2);a[1]=nb_int(3);'
                    'r=nb_lib_libmod_call_add(a,2);if(r.tag!=0||r.u.i!=5)return 1;'
                    'a[1]=nb_float(2.5);r=nb_lib_libmod_call_add(a,2);'
                    'if(r.tag!=7||r.u.f!=4.5)return 2;'
                    'if(nb_lib_libmod_typed_inc(41)!=42)return 3;'
                    'char *gs=nb_lib_libmod_typed_greet("hi");'
                    'if(strcmp(gs,"hi")!=0)return 4;free(gs);'
                    'if(nb_lib_libmod_typed_echo((void*)0x1234)!=(void*)0x1234)return 5;'
                    'if(nb_lib_libmod_typed_gc_count()<=0)return 6;'
                    'puts("ok");return 0;}\n')
        exe = os.path.join(BUILD, "libcaller.exe" if os.name == "nt" else "libcaller")
        rc, out, err = run([CC, "-std=c99", "-O2", caller, lib_out, two_out,
                            "-I", os.path.join(ROOT, "runtime"), "-I", BUILD, "-o", exe])
        if rc != 0:
            fails.append("static_lib: cc failed: " + err)
        else:
            rc, out, err = run([exe])
            if rc != 0 or out != "ok\n":
                fails.append("static_lib: run rc=%d out=%r err=%r" % (rc, out, err))
            else:
                print("PASS v4/static_lib")

    limit_src = os.path.join(BUILD, "gc_limit_env.mud")
    with open(limit_src, "w", encoding="utf-8") as f:
        f.write('let io = import("std/core/io");\n'
                'let map = import("std/core/map");\n'
                'let string = import("std/core/string");\n'
                'let main = lmb () {\n'
                '  var i = 0;\n'
                '  while i < 200 {\n'
                '    let m = map.new();\n'
                '    map.put(m, string.format("k{}", [i]), i);\n'
                '    i = i + 1\n'
                '  };\n'
                '  io.say("ok");\n'
                '  0\n'
                '};\n'
                'export main;\n')
    limit_exe = os.path.join(BUILD, "gc_limit_env.exe" if os.name == "nt" else "gc_limit_env")
    rc, out, err = run([sys.executable, os.path.join(ROOT, "build.py"),
                        limit_src, "--nblc", nblc, "-o", limit_exe])
    if rc != 0:
        fails.append("gc_limit_env: build failed: " + err)
    else:
        env = os.environ.copy()
        env["NB_GC"] = "64"
        rc, out, err = run([limit_exe], env=env)
        if rc != 0 or out != "ok\n":
            fails.append("gc_limit_env: run rc=%d out=%r err=%r" % (rc, out, err))
        else:
            print("PASS v4/gc_limit_env")

    stress_src = os.path.join(BUILD, "gc_stress.mud")
    with open(stress_src, "w", encoding="utf-8") as f:
        f.write('let io = import("std/core/io");\n'
                'let gc = import("std/core/gc");\n'
                'let string = import("std/core/string");\n'
                'let map = import("std/core/map");\n'
                'let vec = import("std/core/vec");\n'
                'let option = import("std/core/option");\n'
                'let main = lmb () {\n'
                '  gc.enable();\n'
                '  var i = 0;\n'
                '  while i < 8 {\n'
                '    let s = string.format("x{}-{}", [i, i + 1]);\n'
                '    let m = map.new();\n'
                '    map.put(m, "k", s);\n'
                '    map.put(m, "j", string.format("j{}", [i]));\n'
                '    map.remove(m, "k");\n'
                '    map.put(m, "k", s);\n'
                '    let v = vec.new();\n'
                '    var j = 0;\n'
                '    while j < 40 {\n'
                '      vec.push(v, j + i);\n'
                '      j = j + 1\n'
                '    };\n'
                '    vec.set(v, 1, 99);\n'
                '    vec.pop(v);\n'
                '    let o = option.some(vec.get(v, 0));\n'
                '    option.unwrap(o);\n'
                '    map.put(m, "v", string.format("v{}", [vec.get(v, 1)]));\n'
                '    i = i + 1\n'
                '  };\n'
                '  io.say("ok");\n'
                '  0\n'
                '};\n'
                'export main;\n')
    stress_exe = os.path.join(BUILD, "gc_stress.exe" if os.name == "nt" else "gc_stress")
    rc, out, err = run([sys.executable, os.path.join(ROOT, "build.py"),
                        stress_src, "--nblc", nblc, "-o", stress_exe])
    if rc != 0:
        fails.append("gc_stress: build failed: " + err)
    else:
        env = os.environ.copy()
        env["NB_GC"] = "stress"
        rc, out, err = run([stress_exe], env=env)
        if rc != 0 or out != "ok\n":
            fails.append("gc_stress: run rc=%d out=%r err=%r" % (rc, out, err))
        else:
            print("PASS v4/gc_stress")

    if "/stage2/" in os.path.abspath(nblc).replace("\\", "/"):
        check("nullable_narrowing", """
let io = import("std/core/io");
let get = lmb (let r<record[a:int]?>)<int> {
  if r is null { return -1 };
  r.a
};
let pick = lmb (let r<record[a:int]?>)<int> {
  if r is null { 0 } else { r.a }
};
let pick2 = lmb (let r<record[a:int]?>)<int> {
  if r is not null { return r.a };
  -1
};
let pick3 = lmb (let r<record[a:int]?>)<int> {
  if r is null { -1 } else if r.a == 1 { 10 } else { r.a }
};
let bump = lmb (let r<record[a:int]?>)<int> {
  if r is null { return -1 };
  r.a = r.a + 1;
  r.a
};
let continue_get = lmb (let r<record[a:int]?>)<int> {
  var n = 0;
  while n < 1 {
    n = 1;
    if r is null { continue };
    return r.a
  };
  -1
};
let break_get = lmb (let r<record[a:int]?>)<int> {
  var n = 0;
  var out = -1;
  while n < 1 {
    n = 1;
    if r is null { break };
    out = r.a
  };
  out
};
let main = lmb ()<int> {
  let ok<record[a:int]?> = record[a: 5];
  let no<record[a:int]?> = null;
  let one<record[a:int]?> = record[a: 1];
  let two<record[a:int]?> = record[a: 2];
  io.say(get(ok));
  io.say(get(no));
  io.say(pick(ok));
  io.say(pick(no));
  io.say(pick2(ok));
  io.say(pick2(no));
  io.say(pick3(one));
  io.say(pick3(two));
  io.say(pick3(no));
  io.say(bump(two));
  io.say(continue_get(ok));
  io.say(continue_get(no));
  io.say(break_get(ok));
  io.say(break_get(no));
  0
};
export main;
""", 0, want_out="5\n-1\n5\n0\n5\n-1\n10\n2\n-1\n3\n5\n-1\n5\n-1\n", run_it=True)

        check("bad_narrow_scope_leak", """
let bad = lmb (let c<int>, let r<record[a:int]?>)<int> {
  if c == 1 {
    if r is null { return 0 };
    let x = r.a;
    x
  } else {
    0
  };
  r.a
};
let main = lmb ()<int> { bad(0, null) };
export main;
""", 1, want_err="field receiver (nullable)")

        check("enum_tag_narrow", """
let io = import("std/core/io");
enum Shape [
  Circle = 0 [ radius: int ],
  Square = 1 [ side: int ],
]
let area = lmb (let s<Shape>)<int> {
  if s.k == 0 { return s.radius * s.radius * 3 };
  s.side * s.side
};
let pick = lmb (let s<Shape>)<int> {
  if s.k == 0 { s.radius } else { s.side }
};
let big_circle = lmb (let s<Shape>)<int> {
  if s.k == 0 and s.radius > 2 { return 1 };
  0
};
let main = lmb ()<int> {
  let a = record[k: 0, radius: 2];
  let b = record[k: 1, side: 5];
  io.say(area(a));
  io.say(area(b));
  io.say(pick(a));
  io.say(pick(b));
  io.say(big_circle(a));
  io.say(big_circle(b));
  0
};
export main;
""", 0, want_out="12\n25\n2\n5\n0\n0\n", run_it=True)

        check("bad_enum_field", """
enum Shape [
  Circle = 0 [ radius: int ],
  Square = 1 [ side: int ],
]
let area = lmb (let s<Shape>)<int> {
  s.radius
};
let main = lmb ()<int> { area(record[k: 0, radius: 1]) };
export main;
""", 1, want_err="no field 'radius'")

        check("bad_enum_ctor_mismatch", """
enum Shape [
  Circle = 0 [ radius: int ],
  Square = 1 [ side: int ],
]
let main = lmb ()<int> {
  let s<Shape> = record[k: 0, side: 3];
  0
};
export main;
""", 1, want_err="enum vs rec")

        check("default_strict_bad", """
let main = lmb () { if "s" { 1 } else { 0 } };
export main;
""", 1, want_err="type mismatch")

        check("explicit_generics", """
let id = lmb<T>(let x<T>)<T> { x };
let first = lmb<T,U>(let x<T>, let y<U>)<T> { x };
let main = lmb ()<int> {
  let a<int> = id(1);
  let b<str> = id("s");
  let c<float> = id(2.5);
  let d<str> = first("a", 1);
  let e<int> = first(2, "b");
  let f<float> = id(3.5);
  0
};
export main;
""", 0)

        check("bad_explicit_generic_arg", """
let id = lmb<T>(let x<T>)<T> { x };
let main = lmb ()<int> {
  let c<int> = id("s");
  0
};
export main;
""", 1, want_err="type mismatch")

        check("bad_explicit_generic_op", """
let plus = lmb<T>(let x<T>)<T> { x + 1 };
let main = lmb ()<int> {
  plus("s");
  0
};
export main;
""", 1, want_err="type mismatch")

        check("bad_generic_enum_bound", """
enum MaybeNum<T: <int,float>> [ None = 0 [ ], Some = 1 [ value: T ] ]
let main = lmb ()<int> {
  let m<MaybeNum<str>> = record[k: 0];
  0
};
export main;
""", 1, want_err="violates generic bound")


        check("generic_single_call_specialize", """
let io = import("std/core/io");
let id3 = lmb<T>(let x<T>)<T> { x };
let add3 = lmb<T>(let a<T>, let b<T>)<T> { a + b };
let main = lmb ()<int> {
  io.say(id3(42));
  io.say(add3(10, 20));
  0
};
export main;
""", 0, want_out="42\n30\n", run_it=True)

        check("generic_inferred_scalar_specialize", """
let io = import("std/core/io");
let id2 = lmb<T>(let x<T>)<T> { x };
let add2 = lmb<T>(let a<T>, let b<T>)<T> { a + b };
let main = lmb ()<int> {
  io.say(id2(9));
  io.say(id2(2.5));
  io.say(add2(3, 4));
  io.say(add2(1.5, 2.5));
  0
};
export main;
""", 0, want_out="9\n2.5\n7\n4\n", run_it=True)

        check("generic_scalar_specialize", """
let io = import("std/core/io");
let add = lmb<T: <int,float>>(let a<T>, let b<T>)<T> { a + b };
let id = lmb<T: <int,float>>(let x<T>)<T> { x };
let main = lmb ()<int> {
  io.say(add(2, 3));
  io.say(add(2.5, 3.5));
  io.say(id<int>(7));
  0
};
export main;
""", 0, want_out="5\n6\n7\n", run_it=True)

        check("set_to_array", """
let io = import("std/core/io");
let array = import("std/core/array");
let set = import("std/core/set");
let main = lmb ()<int> {
  let a<arr<str>> = ["x", "y"];
  let s = set.from_arr(a);
  let out<arr<str>> = set.to_array(s);
  io.say(array.len(out));
  io.say(array.at(out, 1));
  0
};
export main;
""", 0, want_out="2\ny\n", run_it=True)

        check("sort_sorted_vec", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let sort = import("std/core/sort");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 3);
  vec.push(v, 1);
  vec.push(v, 2);
  let s<vec<int>> = sort.sorted_vec(v, lmb (let a<int>, let b<int>)<int> {
    if a < b { -1 } else { if a > b { 1 } else { 0 } }
  });
  io.say(vec.get(s, 0));
  io.say(vec.get(s, 1));
  io.say(vec.get(s, 2));
  0
};
export main;
""", 0, want_out="1\n2\n3\n", run_it=True)

        check("gc_disable_helper", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let main = lmb ()<int> {
  io.say(gc.on());
  gc.disable();
  io.say(gc.on());
  gc.enable();
  io.say(gc.on());
  0
};
export main;
""", 0, want_out="1\n0\n1\n", run_it=True)

        check("gc_toggle", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let main = lmb ()<int> {
  io.say(gc.on());
  gc.limit(0);
  io.say(gc.on());
  gc.enable();
  io.say(gc.on());
  0
};
export main;
""", 0, want_out="1\n0\n1\n", run_it=True)

        check("map_from_arrays", """
let io = import("std/core/io");
let map = import("std/core/map");
let main = lmb ()<int> {
  let ks<arr<str>> = ["a", "b"];
  let vs<arr<int>> = [10, 20];
  let m = map.from_arrays(ks, vs);
  io.say(map.len(m));
  io.say(map.get(m, "b"));
  0
};
export main;
""", 0, want_out="2\n20\n", run_it=True)

        check("vec_from_arr", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let a<arr<int>> = [4, 5, 6];
  let v<vec<int>> = vec.from_arr(a);
  io.say(vec.len(v));
  io.say(vec.get(v, 2));
  0
};
export main;
""", 0, want_out="3\n6\n", run_it=True)

        check("set_functional", """
let io = import("std/core/io");
let set = import("std/core/set");
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2, 3, 4];
  let s = set.from_arr(a);
  let e = set.filter(s, lmb (let x<int>)<int> { if x % 2 == 0 { 1 } else { 0 } });
  io.say(set.len(e));
  io.say(set.has(e, 2));
  io.say(set.has(e, 3));
  0
};
export main;
""", 0, want_out="2\n1\n0\n", run_it=True)

        check("map_functional", """
let io = import("std/core/io");
let map = import("std/core/map");
let main = lmb ()<int> {
  let m = map.new();
  map.put(m, 1, 10);
  map.put(m, 2, 20);
  let m2 = map.map_values(m, lmb (let x<int>)<int> { x + 1 });
  io.say(map.get(m2, 1));
  io.say(map.get(m2, 2));
  let m3 = map.filter_keys(m, lmb (let k<int>)<int> { if k == 2 { 1 } else { 0 } });
  io.say(map.len(m3));
  io.say(map.has(m3, 1));
  io.say(map.get(m3, 2));
  0
};
export main;
""", 0, want_out="11\n21\n1\n0\n20\n", run_it=True)

        check("array_vec_find_index", """
let io = import("std/core/io");
let array = import("std/core/array");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2, 3];
  io.say(array.find_index(a, lmb (let x<int>)<int> { if x == 2 { 1 } else { 0 } }));
  io.say(array.find_index(a, lmb (let x<int>)<int> { if x > 9 { 1 } else { 0 } }));
  let v<vec<int>> = vec.new();
  vec.push(v, 4);
  vec.push(v, 5);
  io.say(vec.find_index(v, lmb (let x<int>)<int> { if x == 5 { 1 } else { 0 } }));
  0
};
export main;
""", 0, want_out="1\n-1\n1\n", run_it=True)

        check("generic_str_specialize", """
let io = import("std/core/io");
let pick = lmb<T: <int,float,str>>(let x<T>)<T> { x };
let main = lmb ()<int> {
  io.say(pick(1));
  io.say(pick(2.5));
  io.say(pick("hi"));
  0
};
export main;
""", 0, want_out="1\n2.5\nhi\n", run_it=True)

        check("try_alias", """
let io = import("std/core/io");
let result = import("std/core/result");
let Res<type> = Result<int,str>;
let f = lmb (let ok<int>)<Res> {
  let v<int> = (if ok == 1 { result.ok<int,str>(7) } else { result.err<int,str>("bad") })?;
  result.ok<int,str>(v + 1)
};
let main = lmb ()<int> {
  io.say(result.is_ok(f(1)));
  io.say(result.unwrap(f(1)));
  io.say(result.is_err(f(0)));
  0
};
export main;
""", 0, want_out="1\n8\n1\n", run_it=True)

        check("set_relations", """
let io = import("std/core/io");
let set = import("std/core/set");
let main = lmb ()<int> {
  let a = set.new();
  set.add(a, 1);
  set.add(a, 2);
  let b = set.new();
  set.add(b, 1);
  set.add(b, 2);
  set.add(b, 3);
  io.say(set.is_subset(a, b));
  io.say(set.is_subset(b, a));
  io.say(set.is_superset(b, a));
  io.say(set.equals(a, b));
  io.say(set.equals(a, a));
  0
};
export main;
""", 0, want_out="1\n0\n1\n0\n1\n", run_it=True)

        check("array_vec_any_all", """
let io = import("std/core/io");
let array = import("std/core/array");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2, 3];
  io.say(array.any(a, lmb (let x<int>)<int> { if x == 2 { 1 } else { 0 } }));
  io.say(array.all(a, lmb (let x<int>)<int> { if x > 0 { 1 } else { 0 } }));
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  io.say(vec.any(v, lmb (let x<int>)<int> { if x > 2 { 1 } else { 0 } }));
  io.say(vec.all(v, lmb (let x<int>)<int> { if x >= 0 { 1 } else { 0 } }));
  0
};
export main;
""", 0, want_out="1\n1\n0\n1\n", run_it=True)

        check("gc_modern_containers", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let map = import("std/core/map");
let set = import("std/core/set");
let sort = import("std/core/sort");
let array = import("std/core/array");
let main = lmb ()<int> {
  gc.limit(32768);
  var i = 0;
  while i < 1000 {
    let m = map.new();
    map.put(m, i, i * 2);
    map.put(m, i + 1, i * 3);
    let s = set.new();
    set.add(s, i);
    set.add(s, i + 1);
    let a<arr<int>> = [3, 1, 2];
    let b<arr<int>> = sort.ints(a);
    i = i + 1
  };
  io.say(gc.on());
  io.say(gc.count() > 0);
  io.say(gc.live() < 4194304);
  0
};
export main;
""", 0, want_out="1\n1\n1\n", run_it=True)

        check("generic_concept_specialize", """
let io = import("std/core/io");
let Numeric<type> = <int, float>;
let add = lmb<T: Numeric>(let a<T>, let b<T>)<T> { a + b };
let main = lmb ()<int> {
  io.say(add(4, 5));
  io.say(add(1.5, 2.5));
  0
};
export main;
""", 0, want_out="9\n4\n", run_it=True)

        check("vec_functional", """
let io = import("std/core/io");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let v<vec<int>> = vec.new();
  vec.push(v, 1);
  vec.push(v, 2);
  vec.push(v, 3);
  let m<vec<int>> = vec.map_vec(v, lmb (let x<int>)<int> { x * 3 });
  io.say(vec.get(m, 2));
  let f<vec<int>> = vec.filter_vec(v, lmb (let x<int>)<int> { if x >= 2 { 1 } else { 0 } });
  io.say(vec.len(f));
  io.say(vec.get(f, 0));
  io.say(vec.reduce_vec(v, 0, lmb (let acc<int>, let x<int>)<int> { acc + x }));
  0
};
export main;
""", 0, want_out="9\n2\n2\n6\n", run_it=True)

        check("array_functional", """
let io = import("std/core/io");
let array = import("std/core/array");
let string = import("std/core/string");
let main = lmb ()<int> {
  let a<arr<int>> = [1, 2, 3, 4];
  let b<arr<int>> = array.map_arr(a, lmb (let x<int>)<int> { x * 2 });
  io.say(array.at(b, 3));
  let c<arr<int>> = array.filter(a, lmb (let x<int>)<int> { if x % 2 == 0 { 1 } else { 0 } });
  io.say(array.len(c));
  io.say(array.at(c, 1));
  let sum = array.reduce(a, 0, lmb (let acc<int>, let x<int>)<int> { acc + x });
  io.say(sum);
  let strs<arr<str>> = array.map_arr(a, lmb (let x<int>)<str> { string.format("{}", [x]) });
  io.say(array.at(strs, 2));
  0
};
export main;
""", 0, want_out="8\n2\n4\n10\n3\n", run_it=True)

        check("map_int_hash", """
let io = import("std/core/io");
let map = import("std/core/map");
let main = lmb ()<int> {
  let m = map.new();
  var i = 0;
  while i < 200 {
    map.put(m, i, i * 2);
    i = i + 1
  };
  var ok = 1;
  i = 0;
  while i < 200 {
    if map.get(m, i) != i * 2 { ok = 0 };
    i = i + 1
  };
  io.say(ok);
  io.say(map.len(m));
  map.remove(m, 50);
  io.say(map.has(m, 50));
  io.say(map.get(m, 51));
  0
};
export main;
""", 0, want_out="1\n200\n0\n102\n", run_it=True)

        check("result_more", """
let io = import("std/core/io");
let array = import("std/core/array");
let result = import("std/core/result");
let main = lmb ()<int> {
  let r1<Result<int,str>> = result.ok<int,str>(5);
  let r2<Result<int,str>> = result.err<int,str>("e");
  let a1<arr<int>> = result.to_array(r1);
  let a2<arr<int>> = result.to_array(r2);
  io.say(array.len(a1));
  io.say(array.len(a2));
  io.say(result.contains(r1, 5));
  io.say(result.contains(r1, 6));
  let inner<Result<int,str>> = result.ok<int,str>(9);
  let nested<Result<Result<int,str>,str>> = result.ok<Result<int,str>,str>(inner);
  let flat<Result<int,str>> = result.flatten(nested);
  io.say(result.unwrap(flat));
  0
};
export main;
""", 0, want_out="1\n0\n1\n0\n9\n", run_it=True)

        check("sort_merge", """
let io = import("std/core/io");
let array = import("std/core/array");
let sort = import("std/core/sort");
let main = lmb ()<int> {
  let a<arr<int>> = [5, 1, 4, 2, 3, 3, 9, 0];
  let b<arr<int>> = sort.ints(a);
  var i = 0;
  while i < array.len(b) {
    io.say(array.at(b, i));
    i = i + 1
  };
  0
};
export main;
""", 0, want_out="0\n1\n2\n3\n3\n4\n5\n9\n", run_it=True)

        check("set_generic", """
let io = import("std/core/io");
let set = import("std/core/set");
let main = lmb ()<int> {
  let si = set.new();
  io.say(set.add(si, 1));
  io.say(set.add(si, 2));
  io.say(set.has(si, 1));
  io.say(set.len(si));
  let ss = set.new();
  io.say(set.add(ss, "a"));
  io.say(set.has(ss, "a"));
  0
};
export main;
""", 0, want_out="1\n1\n1\n2\n1\n1\n", run_it=True)

        check("set_algebra_sort_floats", """
let io = import("std/core/io");
let array = import("std/core/array");
let set = import("std/core/set");
let sort = import("std/core/sort");
let main = lmb ()<int> {
  let a<arr<str>> = ["a", "b"];
  let b<arr<str>> = ["b", "c"];
  let sa = set.from_arr(a);
  let sb = set.from_arr(b);
  let u = set.union(sa, sb);
  let i = set.intersect(sa, sb);
  let d = set.difference(sa, sb);
  io.say(set.len(u));
  io.say(set.len(i));
  io.say(set.len(d));
  let fs<arr<float>> = [2.5, 1.5, 3.5];
  let sf<arr<float>> = sort.floats(fs);
  io.say(array.at(sf, 0));
  io.say(array.at(sf, 2));
  0
};
export main;
""", 0, want_out="3\n1\n1\n1.5\n3.5\n", run_it=True)

        check("set_module", """
let io = import("std/core/io");
let set = import("std/core/set");
let main = lmb ()<int> {
  let s = set.new();
  io.say(set.add(s, "a"));
  io.say(set.add(s, "a"));
  io.say(set.add(s, "b"));
  io.say(set.len(s));
  io.say(set.has(s, "a"));
  io.say(set.remove(s, "a"));
  io.say(set.len(s));
  0
};
export main;
""", 0, want_out="1\n0\n1\n2\n1\n1\n1\n", run_it=True)

        check("string_compare_sort", """
let io = import("std/core/io");
let array = import("std/core/array");
let string = import("std/core/string");
let sort = import("std/core/sort");
let main = lmb ()<int> {
  io.say(string.compare("a", "b"));
  io.say(string.compare("a", "a"));
  io.say(string.compare("b", "a"));
  let a<arr<str>> = ["b", "a", "c"];
  let b<arr<str>> = sort.strs(a);
  io.say(array.at(b, 0));
  io.say(array.at(b, 1));
  io.say(array.at(b, 2));
  0
};
export main;
""", 0, want_out="-1\n0\n1\na\nb\nc\n", run_it=True)

        check("sort_module", """
let io = import("std/core/io");
let array = import("std/core/array");
let sort = import("std/core/sort");
let main = lmb ()<int> {
  let a<arr<int>> = [3, 1, 2];
  let b<arr<int>> = sort.sorted_by<int>(a, lmb (let x<int>, let y<int>)<int> {
    if x < y { 1 } else { if x > y { -1 } else { 0 } }
  });
  io.say(array.at(b, 0));
  io.say(array.at(b, 1));
  io.say(array.at(b, 2));
  let c<arr<int>> = sort.ints(a);
  io.say(array.at(c, 0));
  io.say(array.at(c, 2));
  0
};
export main;
""", 0, want_out="3\n2\n1\n1\n3\n", run_it=True)

        check("for_map_vec", """
let io = import("std/core/io");
let map = import("std/core/map");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let m<map<str,int>> = map.new();
  map.put(m, "a", 1);
  map.put(m, "b", 2);
  for let k in m {
    io.say(k)
  };
  let v<vec<int>> = vec.new();
  vec.push(v, 10);
  vec.push(v, 20);
  for let x in v {
    io.say(x)
  };
  0
};
export main;
""", 0, want_out="a\nb\n10\n20\n", run_it=True)

        check("gc_large_objects", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let array = import("std/core/array");
let main = lmb ()<int> {
  gc.limit(262144);
  var i = 0;
  while i < 40 {
    let a<arr<int>> = array.filled(4096, i);
    i = i + 1
  };
  io.say(gc.on());
  io.say(gc.count() > 0);
  io.say(gc.live() < 4194304);
  0
};
export main;
""", 0, want_out="1\n1\n1\n", run_it=True)

        check("gc_cycle_reclaim", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let string = import("std/core/string");
let Node<type> = record[value: int, next: Node?];
let main = lmb ()<int> {
  io.say(gc.on());
  gc.limit(32768);
  var i = 0;
  while i < 4000 {
    let a<Node> = record[value: i, next: null];
    a.next = a;
    let s = string.format("node-{}", [i]);
    i = i + 1
  };
  io.say(gc.count() > 0);
  io.say(gc.live() < 1048576);
  0
};
export main;
""", 0, want_out="1\n1\n1\n", run_it=True)

        check("syntax_freeze_smoke", """
let io = import("std/core/io");
let result = import("std/core/result");
let option = import("std/core/option");
enum Maybe<T> [
  None = 0 [ ],
  Some = 1 [ value: T ],
]
let Numeric<type> = <int, float>;
let Boxed<T><type> = record[value: T, next: Boxed<T>?];
let id = lmb<T>(let x<T>)<T> { x };
let add = lmb (let a<int>, let b<int>)<int> { a + b };
let inc = lmb (let m<Maybe<int>>)<int> {
  if m.k == 0 { 0 } else { m.value + 1 }
};
let src = lmb (let ok<int>)<Result<int,str>> {
  if ok == 1 { result.ok<int,str>(7) } else { result.err<int,str>("e") }
};
let use = lmb (let x<int>)<Result<int,str>> {
  defer io.say("done");
  let v<int> = src(x)?;
  result.ok<int,str>(v |> add(1) |> id<int>())
};
let main = lmb ()<int> {
  let a = 5;
  let b<int> = a |> add(3) |> id<int>();
  io.say(b);
  let m<Maybe<int>> = record[k: 1, value: 4];
  io.say(inc(m));
  let r = use(1);
  io.say(result.unwrap(r));
  let o<Option<int>> = option.some(9);
  io.say(option.unwrap(o));
  let node<Boxed<int>> = record[value: 1, next: null];
  io.say(node.value);
  0
};
export main, Maybe, Boxed, Numeric;
""", 0, want_out="8\n5\ndone\n8\n9\n1\n", run_it=True)

        check("bad_defer_keyword", """
let defer = 1;
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="reserved keyword 'defer'")

        check("gc_default_reclaim", """
let io = import("std/core/io");
let gc = import("std/core/gc");
let string = import("std/core/string");
let main = lmb ()<int> {
  io.say(gc.on());
  gc.limit(65536);
  var i = 0;
  while i < 5000 {
    let s = string.format("item-{}", [i]);
    i = i + 1
  };
  io.say(gc.count() > 0);
  io.say(gc.live() < 1048576);
  0
};
export main;
""", 0, want_out="1\n1\n1\n", run_it=True)

        check("try_operator", """
let io = import("std/core/io");
let result = import("std/core/result");
let option = import("std/core/option");
let src = lmb (let ok<int>)<Result<int,str>> {
  if ok == 1 { result.ok<int,str>(10) } else { result.err<int,str>("bad") }
};
let use = lmb (let x<int>)<Result<int,str>> {
  defer io.say("cleanup");
  let v<int> = src(x)?;
  result.ok<int,str>(v + 1)
};
let inc = lmb (let o<Option<int>>)<Option<int>> {
  let v<int> = o?;
  option.some(v + 1)
};
let main = lmb ()<int> {
  let r1 = use(1);
  let r2 = use(0);
  io.say(result.is_ok(r1));
  io.say(result.unwrap(r1));
  io.say(result.is_err(r2));
  io.say(result.unwrap_err(r2));
  let o1 = inc(option.some(5));
  let o2 = inc(option.none());
  io.say(o1.value);
  io.say(o2.has);
  0
};
export main;
""", 0, want_out="cleanup\ncleanup\n1\n11\n1\nbad\n6\n0\n", run_it=True)

        check("bad_try_annotation", """
let result = import("std/core/result");
let f = lmb ()<int> {
  let x<int> = result.ok<int,str>(1)?;
  x
};
let main = lmb ()<int> { f(); 0 };
export main;
""", 1, want_err="'?' requires the enclosing function to return Result or Option")

        check("defer_scope", """
let io = import("std/core/io");
let f = lmb ()<int> {
  defer io.say("bye");
  io.say("body");
  7
};
let g = lmb ()<int> {
  defer io.say("outer");
  if 1 { return 3 };
  9
};
let main = lmb ()<int> {
  io.say(f());
  io.say(g());
  var i = 0;
  while i < 2 {
    defer io.say("loop");
    i = i + 1
  };
  var j = 0;
  while 1 {
    defer io.say("brk");
    if j == 0 { j = 1; break }
  };
  0
};
export main;
""", 0, want_out="body\nbye\n7\nouter\n3\nloop\nloop\nbrk\n", run_it=True)

        check("bad_defer_outside", """
defer 1;
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="defer is only allowed inside a block")

        check("pipe_operator", """
let io = import("std/core/io");
let add = lmb (let a<int>, let b<int>)<int> { a + b };
let id = lmb<T>(let x<T>)<T> { x };
let main = lmb ()<int> {
  let x = 5 |> add(3) |> id<int>();
  io.say(x);
  io.say(5 |> add(7));
  0
};
export main;
""", 0, want_out="8\n12\n", run_it=True)

        check("ufcs_generic", """
let io = import("std/core/io");
let id = lmb<T>(let x<T>)<T> { x };
let add = lmb (let a<int>, let b<int>)<int> { a + b };
let main = lmb ()<int> {
  let a = 5;
  io.say(a.id<int>());
  io.say(a.add(7));
  0
};
export main;
""", 0, want_out="5\n12\n", run_it=True)

        check("ufcs_method", """
let io = import("std/core/io");
let add = lmb (let a<int>, let b<int>)<int> { a + b };
let main = lmb ()<int> {
  let a = 5;
  let x<int> = a.add(3);
  io.say(x);
  io.say("ok");
  0
};
export main;
""", 0, want_out="8\nok\n", run_it=True)

        check("enum_match", """
let io = import("std/core/io");
enum Color [ Red = 0 [ ], Blue = 1 [ ] ]
let main = lmb ()<int> {
  let c<Color> = record[k: 1];
  io.say(match c [ 0: 10, 1: 20 ]);
  io.say(match c [ 0: 10, _: 30 ]);
  0
};
export main;
""", 0, want_out="20\n30\n", run_it=True)

        check("bad_enum_match_exhaustive", """
enum Color [ Red = 0 [ ], Blue = 1 [ ] ]
let main = lmb ()<int> {
  let c<Color> = record[k: 1];
  match c [ 0: 10 ];
  0
};
export main;
""", 1, want_err="non-exhaustive enum match")

        check("concept_type_set", """
let Numeric<type> = <int, float>;
let add = lmb<T: Numeric>(let a<T>, let b<T>)<T> { a + b };
let Pair<A, B: Numeric><type> = record[a: A, b: B];
let main = lmb ()<int> {
  let x<int> = add(1, 2);
  let y<float> = add(1.5, 2.5);
  let p<Pair<str, int>> = record[a: "x", b: 1];
  0
};
export main;
""", 0)

        check("bad_concept_type_set", """
let Numeric<type> = <int, float>;
let add = lmb<T: Numeric>(let a<T>, let b<T>)<T> { a + b };
let main = lmb ()<int> { add("a", "b"); 0 }; export main;
""", 1, want_err="type mismatch")



        check("generic_type_bounds", """
let NumPair<A, B: <int,float>><type> = record[a: A, b: B];
let NumBox<T: <int,float>><type> = record[value: T];
enum MaybeNum<T: <int,float>> [ None = 0 [ ], Some = 1 [ value: T ] ]
let main = lmb ()<int> {
  let p<NumPair<str, int>> = record[a: "x", b: 1];
  let b<NumBox<float>> = record[value: 2.5];
  let m<MaybeNum<int>> = record[k: 1, value: 3];
  0
};
export main;
""", 0)

        check("bad_generic_type_bounds", """
let NumPair<A, B: <int,float>><type> = record[a: A, b: B];
let main = lmb ()<int> {
  let p<NumPair<str, str>> = record[a: "x", b: "s"];
  0
};
export main;
""", 1, want_err="type mismatch")






        check("result_std", """
let io = import("std/core/io");
let result = import("std/core/result");
let main = lmb ()<int> {
  let a<Result<int, str>> = result.ok(5);
  let b<Result<int, str>> = result.err("bad");
  io.say(result.is_ok(a));
  io.say(result.is_ok(b));
  io.say(result.unwrap_or(a, 0));
  io.say(result.unwrap_or(b, 9));
  0
};
export main;
""", 0, want_out="1\n0\n5\n9\n", run_it=True)

        check("result_combinators", """
let io = import("std/core/io");
let string = import("std/core/string");
let result = import("std/core/result");
let main = lmb ()<int> {
  let a<Result<int, str>> = result.ok(5);
  let b<Result<int, str>> = result.err("bad");
  let c<Result<str, str>> = result.map(a, lmb (let x<int>)<str> { string.format("v={}", [x]) });
  io.say(result.unwrap_or(c, "x"));
  let d<Result<int, str>> = result.map_err(b, lmb (let e<str>)<str> { string.format("E:{}", [e]) });
  io.say(result.unwrap_or(d, 7));
  let e<Result<str, str>> = result.and_then(a, lmb (let x<int>)<Result<str, str>> { result.ok("ok") });
  io.say(result.unwrap_or(e, "no"));
  io.say(result.unwrap_or_else(b, lmb ()<int> { 11 }));
  0
};
export main;
""", 0, want_out="v=5\n7\nok\n11\n", run_it=True)

        check("result_map_or", """
let io = import("std/core/io");
let result = import("std/core/result");
let main = lmb ()<int> {
  let a<Result<int, str>> = result.ok(2);
  let b<Result<int, str>> = result.err("bad");
  io.say(result.map_or(a, 0, lmb (let x<int>)<int> { x * 3 }));
  io.say(result.map_or(b, 7, lmb (let x<int>)<int> { x * 3 }));
  io.say(result.map_or_else(b, lmb (let e<str>)<int> { 9 }, lmb (let x<int>)<int> { x * 3 }));
  0
};
export main;
""", 0, want_out="6\n7\n9\n", run_it=True)

        check("result_option", """
let io = import("std/core/io");
let option = import("std/core/option");
let result = import("std/core/result");
let main = lmb ()<int> {
  let a<Result<int, str>> = result.ok(4);
  let o<Option<int>> = result.to_option(a);
  io.say(option.unwrap_or(o, 0));
  let b<Result<int, str>> = result.from_option(o, "none");
  io.say(result.unwrap_or(b, 0));
  0
};
export main;
""", 0, want_out="4\n4\n", run_it=True)

        check("result_unwrap", """
let io = import("std/core/io");
let result = import("std/core/result");
let main = lmb ()<int> {
  let a<Result<int, str>> = result.ok(3);
  let b<Result<int, str>> = result.err("e");
  io.say(result.unwrap(a));
  io.say(result.expect(a, "no"));
  io.say(result.unwrap_err(b));
  0
};
export main;
""", 0, want_out="3\n3\ne\n", run_it=True)

        check("result_or", """
let io = import("std/core/io");
let result = import("std/core/result");
let main = lmb ()<int> {
  let b<Result<int, str>> = result.err("bad");
  let a<Result<int, str>> = result.ok(5);
  let c<Result<int, str>> = result.or_else(b, lmb (let e<str>)<Result<int, str>> { result.ok(7) });
  io.say(result.unwrap_or(c, 0));
  let d<Result<int, str>> = result.or_with(b, a);
  io.say(result.unwrap_or(d, 0));
  0
};
export main;
""", 0, want_out="7\n5\n", run_it=True)

        check("export_type", """
let Point<type> = record[x: int, y: int];
let make = lmb ()<Point> { record[x: 1, y: 2] };
let main = lmb ()<int> { let p<Point> = make(); 0 };
export Point, main;
""", 0)

        check("bad_export_type", """
let Point<type> = record[x: int, y: int];
let main = lmb ()<int> { 0 };
export Missing, main;
""", 1, want_err="not a top-level binding")

        check("recursive_alias", """
let Node<type> = record[value: int, next: Node?];
let sum = lmb (let n<Node>)<int> {
  let nx<Node?> = n.next;
  if nx is null { n.value } else { n.value + sum(nx) }
};
let main = lmb ()<int> {
  let a<Node> = record[value: 1, next: record[value: 2, next: null]];
  sum(a);
  0
};
export main;
""", 0)

        check("recursive_generic_alias", """
let List<T><type> = record[value: T, next: List<T>?];
let sum = lmb (let l<List<int>>)<int> {
  let next<List<int>?> = l.next;
  if next is null { l.value } else { l.value + sum(next) }
};
let main = lmb ()<int> {
  let tail<List<int>> = record[value: 2, next: null];
  let head<List<int>> = record[value: 1, next: tail];
  sum(head);
  0
};
export main;
""", 0)

        check("recursive_generic_enum", """
enum Tree<T> [
  Leaf = 0 [ value: T ],
  Branch = 1 [ left: Tree<T>, right: Tree<T> ],
]
let sum = lmb (let t<Tree<int>>)<int> {
  if t.k == 0 { t.value } else { sum(t.left) + sum(t.right) }
};
let main = lmb ()<int> {
  let leaf<Tree<int>> = record[k: 0, value: 1];
  let tree<Tree<int>> = record[k: 1, left: leaf,
    right: record[k: 0, value: 2]];
  sum(tree);
  0
};
export main;
""", 0)

        check("generic_enum", """
enum Maybe<T> [
  None = 0 [ ],
  Some = 1 [ value: T ],
]
let unwrap_or = lmb (let m<Maybe<int>>, let d<int>)<int> {
  if m.k == 1 { m.value } else { d }
};
let main = lmb ()<int> {
  let a<Maybe<int>> = record[k: 1, value: 3];
  let b<Maybe<str>> = record[k: 1, value: "s"];
  let c<Maybe<int>> = record[k: 0];
  unwrap_or(a, 0);
  0
};
export main;
""", 0)

        check("bad_generic_enum", """
enum Maybe<T> [
  None = 0 [ ],
  Some = 1 [ value: T ],
]
let main = lmb ()<int> {
  let a<Maybe<int>> = record[k: 1, value: "s"];
  0
};
export main;
""", 1, want_err="type mismatch")

        check("generic_type_alias", """
let Pair<A, B><type> = record[first: A, second: B];
let Box<T><type> = Option<T>;
let IntPair<type> = Pair<int, str>;
let option = import("std/core/option");
let main = lmb ()<int> {
  let p<Pair<int, str>> = record[first: 1, second: "a"];
  let q<Pair<str, int>> = record[first: "b", second: 2];
  let r<IntPair> = record[first: 3, second: "c"];
  let b<Box<int>> = option.some(4);
  0
};
export main;
""", 0)

        check("bad_generic_type_alias", """
let Pair<A, B><type> = record[first: A, second: B];
let main = lmb ()<int> {
  let p<Pair<int, str>> = record[first: 1, second: 2];
  0
};
export main;
""", 1, want_err="type mismatch")

        check("explicit_call_type_args", """
let id = lmb<T>(let x<T>)<T> { x };
let first = lmb<T, U: <int,float>>(let x<T>, let y<U>)<T> { x };
let main = lmb ()<int> {
  let a<int> = id<int>(1);
  let b<str> = id<str>("s");
  let c<str> = first<str, int>("a", 2);
  0
};
export main;
""", 0)

        check("bad_explicit_call_type_arg", """
let id = lmb<T>(let x<T>)<T> { x };
let first = lmb<T, U: <int,float>>(let x<T>, let y<U>)<T> { x };
let main = lmb ()<int> {
  first<str, str>("a", "b");
  0
};
export main;
""", 1, want_err="type mismatch")

        check("type_alias", """
let array = import("std/core/array");
let NumList<type> = arr<int>;
let Row<type> = record[x: int, y: str];
let sum = lmb (let a<NumList>)<int> { array.len(a) };
let main = lmb ()<int> {
  let a<NumList> = [1, 2, 3];
  let r<Row> = record[x: 1, y: "a"];
  sum(a);
  0
};
export main;
""", 0)

        check("bad_type_alias", """
let NumList<type> = arr<int>;
let main = lmb ()<int> {
  let a<NumList> = ["x"];
  0
};
export main;
""", 1, want_err="type mismatch")

        check("explicit_generic_bounds", """
let add = lmb<T: <int,float>>(let a<T>, let b<T>)<T> { a + b };
let main = lmb ()<int> {
  let x<int> = add(1, 2);
  let y<float> = add(1.5, 2.5);
  0
};
export main;
""", 0)

        check("bad_explicit_generic_bound_arg", """
let add = lmb<T: <int,float>>(let a<T>, let b<T>)<T> { a + b };
let main = lmb ()<int> {
  add("a", "b");
  0
};
export main;
""", 1, want_err="type mismatch")

        check("generic_composite_specialize", """
let io = import("std/core/io");
let array = import("std/core/array");
let Box<T><type> = record[value: T];
let first = lmb<T>(let xs<arr<T>>)<T> { array.at(xs, 0) };
let getv = lmb<T>(let b<Box<T>>)<T> { b.value };
let main = lmb ()<int> {
  let a<arr<int>> = [7, 8];
  io.say(first(a));
  let s<arr<str>> = ["x", "y"];
  io.say(first(s));
  let b<Box<int>> = record[value: 42];
  io.say(getv(b));
  let c<Box<str>> = record[value: "ok"];
  io.say(getv(c));
  0
};
export main;
""", 0, want_out="7\nx\n42\nok\n", run_it=True)

        check("generic_explicit_typearg_specialize", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  let a<int> = make<int>();
  let b<float> = make<float>();
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="1\n1.5\n", run_it=True)

        check("generic_local_type_substitution", """
let io = import("std/core/io");
let calc = lmb<T>(let x<T>, let y<T>)<T> {
  let a<T> = x;
  let b<T> = a + y;
  b
};
let main = lmb ()<int> {
  io.say(calc(2, 3));
  io.say(calc(1.5, 2.0));
  0
};
export main;
""", 0, want_out="5\n3.5\n", run_it=True)

        check("generic_inferred_return_typearg", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  let a<int> = make();
  let b<float> = make();
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="1\n1.5\n", run_it=True)

        check("generic_transitive_specialize", """
let io = import("std/core/io");
let Box<T><type> = record[value: T];
let getv = lmb<T>(let b<Box<T>>)<T> { b.value };
let wrap = lmb<T>(let b<Box<T>>)<T> { getv(b) };
let down = lmb<T>(let b<Box<T>>, let n<int>)<T> {
  if n <= 0 { wrap(b) } else { down(b, n - 1) }
};
let main = lmb ()<int> {
  let bi<Box<int>> = record[value: 42];
  let bs<Box<str>> = record[value: "ok"];
  io.say(wrap(bi));
  io.say(wrap(bs));
  io.say(down(bi, 2));
  0
};
export main;
""", 0, want_out="42\nok\n42\n", run_it=True)

        check("bad_generic_bound_op", """
let Mix<type> = <int, str>;
let plus = lmb<T: Mix>(let x<T>, let y<T>)<T> { x + y };
let main = lmb ()<int> {
  let a<int> = plus(1, 2);
  0
};
export main;
""", 1, want_err="generic bound allows")

        check("generic_spec_closure", """
let io = import("std/core/io");
let conv = lmb<T>(let x<int>)<T> { x<T> };
let via = lmb<T>(let x<int>)<T> { conv(x) };
let main = lmb ()<int> {
  let a<float> = via(3);
  io.say(a);
  0
};
export main;
""", 0, want_out="3\n", run_it=True)

        check("bad_generic_nonconverge", """
let grow = lmb<T>(let x<T>)<int> { grow([x]) };
let main = lmb ()<int> { grow(1); 0 };
export main;
""", 1, want_err="does not converge")

        check("generic_call_bound_propagation", """
let io = import("std/core/io");
let wide = lmb<T: <int, float, str>>(let x<T>)<T> { x };
let narrow = lmb<T: <int, float>>(let x<T>)<T> { wide(x) };
let main = lmb ()<int> {
  io.say(narrow(7));
  io.say(narrow(2.5));
  0
};
export main;
""", 0, want_out="7\n2.5\n", run_it=True)

        check("bad_generic_call_bound", """
let num = lmb<T: <int, float>>(let x<T>)<T> { x };
let anyt = lmb<T: <int, float, str>>(let x<T>)<T> { num(x) };
let main = lmb ()<int> { let a<int> = anyt(1); 0 };
export main;
""", 1, want_err="type argument violates generic bound")

        check("bad_generic_fn_bound", """
let call = lmb<T: <int, float>>(let f<fn(T)<T>>)<T> { f(1<T>) };
let outer = lmb<T: <int, float, str>>(let f<fn(T)<T>>)<T> { call(f) };
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="type argument violates generic bound")

        check("bad_generic_enum_bound_call", """
let result = import("std/core/result");
let use = lmb<T: <int, float>>(let x<Result<T, str>>)<T> { result.unwrap(x) };
let outer = lmb<T: <int, float, str>>(let x<Result<T, str>>)<T> { use(x) };
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="type argument violates generic bound")

        check("bad_generic_infer_ambiguous", """
let mk = lmb<T>()<T> { 0<T> };
let main = lmb ()<int> { let x = mk(); 0 };
export main;
""", 1, want_err="cannot infer generic type argument")

        check("bad_generic_type_bound_propagation", """
let Box<T: <int, float>><type> = record[value: T];
let f = lmb<T: <int, float, str>>(let x<Box<T>>)<Box<T>> { x };
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="violates generic bound")

        check("generic_unannotated_param_explicit", """
let io = import("std/core/io");
let cast = lmb<T>(let x) { x<T> };
let main = lmb ()<int> {
  let b<float> = cast<float>(3);
  let c<int> = cast<int>(3.5);
  io.say(b + 0.5);
  io.say(c);
  0
};
export main;
""", 0, want_out="3.5\n3\n", run_it=True)

        check("generic_function_alias", """
let io = import("std/core/io");
let cast = lmb<T>(let x) { x<T> };
let main = lmb ()<int> {
  let f = cast;
  let g = f;
  let b<float> = g<float>(3);
  io.say(b + 0.5);
  0
};
export main;
""", 0, want_out="3.5\n", run_it=True)

        check("generic_local_method_alias", """
let io = import("std/core/io");
let Box<T><type> = record[value: T];
let getv = lmb<T>(let b<Box<T>>)<T> { b.value };
let main = lmb ()<int> {
  let g = getv;
  let b<Box<int>> = record[value: 42];
  io.say(b.g());
  0
};
export main;
""", 0, want_out="42\n", run_it=True)

        check("generic_function_value_specialize", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let call = lmb (let f<fn()<int>>)<int> { f() };
let main = lmb ()<int> {
  let a<int> = call(make);
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_function_value_generic_callback", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let call = lmb<U>(let f<fn()<U>>)<U> { f() };
let main = lmb ()<int> {
  let a<int> = call(make);
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        with open(os.path.join(BUILD, "callback_mod.mud"), "w", encoding="utf-8") as mf:
            mf.write("let make = lmb<T>()<T> { 1.5<T> };\nexport make;\n")
        check("generic_module_callback", """
let io = import("std/core/io");
let m = import("callback_mod");
let call = lmb (let f<fn()<int>>)<int> { f() };
let main = lmb ()<int> {
  let a<int> = call(m.make);
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_typed_callback_binding", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  let f<fn()<int>> = make;
  let a<int> = f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_tail_callback_return", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let pick = lmb ()<fn()<int>> { make };
let main = lmb ()<int> {
  let f = pick();
  let a<int> = f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_assign_callback", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  var f<fn()<int>> = lmb ()<int> { 0 };
  f = make;
  let a<int> = f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_return_stmt_callback", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let pick = lmb ()<fn()<int>> {
  if 1 == 1 { return make; };
  lmb ()<int> { 0 }
};
let main = lmb ()<int> {
  let f = pick();
  let a<int> = f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_field_assign_callback", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  var r<record[f: fn()<int>]> = record[f: lmb ()<int> { 0 }];
  r.f = make;
  let a<int> = r.f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_literal_callbacks", """
let io = import("std/core/io");
let array = import("std/core/array");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  let r<record[f: fn()<int>]> = record[f: make];
  let a<int> = r.f();
  let xs<arr<fn()<int>>> = [make, make];
  let b<int> = array.at(xs, 1)();
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="1\n1\n", run_it=True)

        check("generic_call_literal_callbacks", """
let io = import("std/core/io");
let array = import("std/core/array");
let make = lmb<T>()<T> { 1.5<T> };
let call_rec = lmb (let r<record[f: fn()<int>]>)<int> { r.f() };
let call_arr = lmb (let xs<arr<fn()<int>>>)<int> { array.at(xs, 0)() };
let main = lmb ()<int> {
  let a<int> = call_rec(record[f: make]);
  let b<int> = call_arr([make]);
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="1\n1\n", run_it=True)

        check("generic_tail_literal_callback", """
let io = import("std/core/io");
let array = import("std/core/array");
let make = lmb<T>()<T> { 1.5<T> };
let pick_rec = lmb ()<record[f: fn()<int>]> { record[f: make] };
let pick_arr = lmb ()<arr<fn()<int>>> { [make, make] };
let main = lmb ()<int> {
  let r = pick_rec();
  let xs = pick_arr();
  let a<int> = r.f();
  let b<int> = array.at(xs, 1)();
  io.say(a);
  io.say(b);
  0
};
export main;
""", 0, want_out="1\n1\n", run_it=True)

        check("generic_assign_literal_callback", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let main = lmb ()<int> {
  var r<record[f: fn()<int>]> = record[f: lmb ()<int> { 0 }];
  r = record[f: make];
  let a<int> = r.f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        check("generic_return_literal_callback", """
let io = import("std/core/io");
let make = lmb<T>()<T> { 1.5<T> };
let pick = lmb ()<record[f: fn()<int>]> {
  if 1 == 1 { return record[f: make]; };
  record[f: lmb ()<int> { 0 }]
};
let main = lmb ()<int> {
  let r = pick();
  let a<int> = r.f();
  io.say(a);
  0
};
export main;
""", 0, want_out="1\n", run_it=True)

        loose_src = os.path.join(BUILD, "default_strict_loose.mud")
        with open(loose_src, "w", encoding="utf-8") as f:
            f.write('let main = lmb () { if "s" { 1 } else { 0 } };\n'
                    'export main;\n')
        rc, out, err = run([nblc, os.path.basename(loose_src), "-I",
                            stage_root, "--loose", "-c"], cwd=BUILD)
        if rc != 0:
            fails.append("default_strict_loose: rc=%d stdout=%s stderr=%s" %
                         (rc, out, err))
        else:
            print("PASS v4/default_strict_loose")

        strict_out = os.path.join(BUILD, "compiler_strict.c")
        rc, out, err = run([nblc, os.path.join(ROOT, "stage2", "nblc.mud"),
                            "-I", stage_root, "--strict", "-c",
                            "-o", strict_out])
        if rc != 0:
            fails.append("compiler_strict: rc=%d\nstdout=%s\nstderr=%s" %
                         (rc, out, err))
        else:
            print("PASS v4/compiler_strict")

        clean_src = os.path.join(BUILD, "strict_std_stage2_clean.mud")
        with open(clean_src, "w", encoding="utf-8") as f:
            f.write('let io = import("std/core/io");\n'
                    'let fs = import("std/core/fs");\n'
                    'let string = import("std/core/string");\n'
                    'let gc = import("std/core/gc");\n'
                    'let array = import("std/core/array");\n'
                    'let rec = import("std/core/record");\n'
                    'let typ = import("std/core/type");\n'
                    'let vec = import("std/core/vec");\n'
                    'let map = import("std/core/map");\n'
                    'let option = import("std/core/option");\n'
                    'let result = import("std/core/result");\n'
                    'let sort = import("std/core/sort");\n'
                    'let set = import("std/core/set");\n'
                    'let flow = import("std/core/flow");\n'
                    'let main = lmb ()<int> { 0 };\n'
                    'export main;\n')
        rc, out, err = run([nblc, os.path.basename(clean_src), "-I",
                            stage_root, "--strict-std", "-c"], cwd=BUILD)
        if rc != 0:
            fails.append("strict_std_stage2_clean: rc=%d\nstdout=%s\nstderr=%s" %
                         (rc, out, err))
        else:
            print("PASS v4/strict_std_stage2_clean")


        check("trait_impl_dispatch", """
let io = import("std/core/io");
let string = import("std/core/string");
let Numeric<type> = <int, float>;
let Point<type> = record[x: int, y: int];
let Show = trait[
  show: fn(Self)<str>
];
let Show<Point> = impl[
  show: lmb (let self<Point>)<str> { string.format("({},{})", [self.x, self.y]) }
];
let Show<int> = impl[
  show: lmb (let self<int>)<str> { string.format("{}", [self]) }
];
let render = lmb<T: Show>(let x<T>)<str> { x.show() };
let dbl = lmb<T: Numeric>(let v<T>)<T> { v + v };
let main = lmb ()<int> {
  let p<Point> = record[x: 3, y: 4];
  let d = dbl(21);
  io.write(io.stdout, string.format("{}|{}|{}|{}|{}\\n", [
    p.show(), (99).show(), Show<Point>.show(p), render(p), render(d)
  ]));
  0
};
export main;
""", 0, want_out="(3,4)|99|(3,4)|(3,4)|42\n", run_it=True)

        check("bad_trait_missing_method", """
let Show = trait[ show: fn(Self)<str>, tag: fn(Self)<int> ];
let Show<int> = impl[
  show: lmb (let self<int>)<str> { "x" }
];
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="missing trait method")

        check("bad_trait_not_impl", """
let Show = trait[ show: fn(Self)<str> ];
let Show<int> = impl[
  show: lmb (let self<int>)<str> { "x" }
];
let render = lmb<T: Show>(let x<T>)<str> { x.show() };
let main = lmb ()<int> { render("nope"); 0 };
export main;
""", 1, want_err="does not implement trait")

        check("bad_trait_duplicate_impl", """
let Show = trait[ show: fn(Self)<str> ];
let Show<int> = impl[ show: lmb (let self<int>)<str> { "a" } ];
let Show<int> = impl[ show: lmb (let self<int>)<str> { "b" } ];
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="duplicate trait impl")

        check("flow_workflow", """
let io = import("std/core/io");
let string = import("std/core/string");
let result = import("std/core/result");
let flow = import("std/core/flow");
let s_add = lmb (let x<int>)<Result<int, str>> { result.ok<int, str>(x + 10) };
let s_mul = lmb (let x<int>)<Result<int, str>> { result.ok<int, str>(x * 2) };
let s_lim = lmb (let x<int>)<Result<int, str>> {
  if x > 50 { result.err<int, str>("big") } else { result.ok<int, str>(x) }
};
let main = lmb ()<int> {
  let wf1 = flow.new<int, str>();
  flow.step(wf1, "add", s_add);
  flow.step_if(wf1, 1, "mul", s_mul);
  flow.step_if(wf1, 0, "skip", s_mul);
  let wf2 = flow.new<int, str>();
  flow.step(wf2, "lim", s_lim);
  let wf = flow.compose(wf1, wf2);
  let r1 = flow.run_trace(wf, 5);
  let r2 = flow.run_trace(wf, 20);
  io.write(io.stdout, string.format("{}|{}|{}|{}\\n", [
    flow.len(wf), result.unwrap_or(r1.res, -1), result.is_err(r2.res), r2.failed_at
  ]));
  0
};
export main;
""", 0, want_out="3|30|1|lim\n", run_it=True)

        check("flow_sugar", """
let io = import("std/core/io");
let string = import("std/core/string");
let result = import("std/core/result");
let flow = import("std/core/flow");
let vec = import("std/core/vec");
let s_add = lmb (let x<int>)<Result<int, str>> { result.ok<int, str>(x + 10) };
let s_mul = lmb (let x<int>)<Result<int, str>> { result.ok<int, str>(x * 2) };
let s_lim = lmb (let x<int>)<Result<int, str>> {
  if x > 50 { result.err<int, str>("big") } else { result.ok<int, str>(x) }
};
let main = lmb ()<int> {
  let log<vec<str>> = vec.new();
  let hk = lmb (let nm<str>, let v<int>)<null> { vec.push(log, nm); null };
  let base = flow<int, str>[
    s_add,
    "mul": s_mul if 1,
    "skip": s_mul if 0,
  ];
  let wf = flow<int, str>[
    on: hk,
    ...base,
    "lim": s_lim,
  ];
  let r1 = flow.run_trace(wf, 5);
  let r2 = flow.run_trace(wf, 20);
  io.write(io.stdout, string.format("{}|{}|{}|{}|{}\\n", [
    flow.len(wf), result.unwrap_or(r1.res, -1), result.is_err(r2.res), r2.failed_at, vec.len(log)
  ]));
  0
};
export main;
""", 0, want_out="3|30|1|lim|6\n", run_it=True)

        check("pipe_placeholder", """
let io = import("std/core/io");
let string = import("std/core/string");
let sub = lmb (let a<int>, let b<int>)<int> { a - b };
let mul_add = lmb (let a<int>, let b<int>, let c<int>)<int> { a * b + c };
let dbl = lmb (let x<int>)<int> { x * 2 };
let inc = lmb (let x<int>)<int> { x + 1 };
let main = lmb ()<int> {
  var hits = 0;
  let next = lmb ()<int> { hits = hits + 1; 7 };
  let r1 = 3 |> sub(10, -);
  let r2 = 3 |> sub(-, 10);
  let r3 = 5 |> mul_add(2, -, 1);
  let r4 = next() |> sub(-, -);
  let r5 = 4 |> sub(-1);
  let r6 = 3 |> inc |> dbl;
  io.write(io.stdout, string.format("{}|{}|{}|{}|{}|{}|{}\\n", [r1, r2, r3, r4, hits, r5, r6]));
  0
};
export main;
""", 0, want_out="7|-7|11|0|1|5|8\n", run_it=True)

        check("flow_implicit_fn", """
let io = import("std/core/io");
let string = import("std/core/string");
let result = import("std/core/result");
let flow = import("std/core/flow");
let vec = import("std/core/vec");
let s_add = lmb (let x<int>)<Result<int, str>> { result.ok<int, str>(x + 10) };
let s_mul = lmb (let x<int>)<Result<int, str>> { result.ok<int, str>(x * 2) };
let s_lim = lmb (let x<int>)<Result<int, str>> {
  if x > 50 { result.err<int, str>("big") } else { result.ok<int, str>(x) }
};
let main = lmb ()<int> {
  let sub = flow<int, str>[ s_add, "mul": s_mul if 1 ];
  let r1 = sub(3);
  let r2 = 3 |> sub;
  let r3 = 3 |> flow<int, str>[ s_add, s_mul ];
  let outer = flow<int, str>[ "sub": sub, "lim": s_lim ];
  let r4 = 5 |> outer;
  let r5 = r1 |> result.and_then(-, outer);
  let fn_v<fn(int)<Result<int, str>>> = sub;
  let r6 = fn_v(4);
  let xs<vec<int>> = vec.new();
  vec.push(xs, 1);
  vec.push(xs, 2);
  let ys<vec<Result<int, str>>> = vec.map_vec(xs, sub);
  let y0 = result.unwrap_or(vec.get(ys, 0), -1);
  let y1 = result.unwrap_or(vec.get(ys, 1), -1);
  let tr = 5 |> flow.run_trace(outer, -);
  let adder = record[ bias: 100, __call: lmb (let x<int>)<int> { x + 100 } ];
  let r7 = 5 |> adder;
  io.write(io.stdout, string.format("{}|{}|{}|{}|{}|{}|{}|{}|{}|{}\\n", [
    result.unwrap_or(r1, -1),
    result.unwrap_or(r2, -1),
    result.unwrap_or(r3, -1),
    result.unwrap_or(r4, -1),
    result.is_err(r5),
    result.unwrap_or(r6, -1),
    y0, y1,
    flow.len(outer),
    r7
  ]));
  0
};
export main;
""", 0, want_out="26|26|26|30|1|28|22|24|2|105\n", run_it=True)

        check("bad_flow_unknown_type", """
let result = import("std/core/result");
let flow = import("std/core/flow");
let main = lmb ()<int> {
  let wk = flow<Ctx, E>[];
  0
};
export main;
""", 1, want_err="unknown type 'Ctx'")

        check("flow_pure_and_lift", """
let io = import("std/core/io");
let string = import("std/core/string");
let result = import("std/core/result");
let flow = import("std/core/flow");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let add   = lmb (let x<int>)<int> { x + 2 };
  let times = lmb (let x<int>)<int> { x * 2 };
  let limit = lmb (let x<int>)<Result<int, str>> {
    if x > 50 { result.err<int, str>("big") } else { result.ok<int, str>(x) }
  };
  let log<vec<str>> = vec.new();
  let hk = lmb (let nm<str>, let v<int>)<null> { vec.push(log, nm); null };
  let p_base = flow<int>[ add, times ];
  let p_wk = flow<int>[ on: hk, ...p_base, "plus1": lmb (let x<int>)<int> { x + 1 } ];
  let a<int> = 3 |> p_wk;
  let m_wk = flow<int, str>[
    add,
    "mul": times if 1,
    "skip": times if 0,
    limit,
  ];
  let b = 3 |> m_wk;
  let c = 30 |> m_wk;
  let outer = flow<int, str>[ "prep": p_base, "lim": limit ];
  let d = 5 |> outer;
  io.write(io.stdout, string.format("{}|{}|{}|{}|{}|{}\\n", [
    a, vec.len(log), result.unwrap_or(b, -1), result.is_err(c), result.unwrap_or(d, -1), flow.len(m_wk)
  ]));
  0
};
export main;
""", 0, want_out="11|3|10|1|14|3\n", run_it=True)

        check("short_lambda", """
let io = import("std/core/io");
let string = import("std/core/string");
let result = import("std/core/result");
let flow = import("std/core/flow");
let vec = import("std/core/vec");
let main = lmb ()<int> {
  let f1 = lmb (x<int>)<int> { x + 1 };
  let f2 = lmb (a<int>, let b<int>, var c<int>)<int> { c = c + a + b; c };
  let f3<fn(int)<int>> = lmb (x) { x * 3 };
  let p_wk = flow<int>[
    lmb (x) { x + 2 },
    lmb (x) { x * 2 },
  ];
  let m_wk = flow<int, str>[
    lmb (x) { x + 2 },
    lmb (x) { x * 2 },
    lmb (x<int>)<Result<int, str>> {
      if x > 50 { result.err<int, str>("big") } else { result.ok<int, str>(x) }
    },
  ];
  let xs<vec<int>> = vec.new();
  vec.push(xs, 1);
  vec.push(xs, 2);
  let ys<vec<int>> = vec.map_vec(xs, lmb (x) { x * 10 });
  let r_p = 3 |> p_wk;
  let r_m = 3 |> m_wk;
  io.write(io.stdout, string.format("{}|{}|{}|{}|{}|{}|{}\\n", [
    f1(10), f2(1, 2, 3), f3(4), r_p, result.unwrap_or(r_m, -1), vec.get(ys, 0), vec.get(ys, 1)
  ]));
  0
};
export main;
""", 0, want_out="11|6|12|10|10|10|20\n", run_it=True)

        check("bad_inferred_lambda_call", """
let f = lmb (x<int>)<int> { x + 1 };
let g = lmb (x) { f(x) };
let main = lmb ()<int> {
  g("bad");
  0
};
export main;
""", 1, want_err="type mismatch: arg 0 (int vs str)")

        check("import_sugar", """
import "std/core/io";
import wf: "std/core/flow";
import [
  "std/core/string",
  res: "std/core/result",
  "std/core/vec",
];
let main = lmb ()<int> {
  let w = wf.pure_new<int>();
  wf.pure_step(w, "add", lmb (x<int>)<int> { x + 5 });
  wf.pure_step(w, "mul", lmb (x<int>)<int> { x * 2 });
  let v = 3 |> w;
  let r = res.ok<int, str>(v);
  let xs<vec<int>> = vec.new();
  vec.push(xs, res.unwrap_or(r, -1));
  io.write(io.stdout, string.format("OK:{}|{}\\n", [vec.get(xs, 0), vec.len(w.steps)]));
  0
};
export main;
""", 0, want_out="OK:16|2\n", run_it=True)

        # flow<...>[...] 字面量不依赖用户把 std/core/flow 绑定为 `flow`（隐式依赖）。
        check("flow_literal_no_import", """
import io: "std/core/io";
import "std/core/string";
let inc = lmb (x<int>)<int> { x + 1 };
let add_int = lmb (a<int>, b<int>)<int> { a + b };
let main = lmb ()<int> {
  let p = flow<int>[ inc, lmb (n) { n * 2 } ];
  let a<int> = 3 |> add_int(10, -) |> p;
  let flow = 7;
  let b<int> = flow |> p;
  io.write(io.stdout, string.format("OK:{}|{}\\n", [a, b]));
  0
};
export main;
""", 0, want_out="OK:28|16\n", run_it=True)

        check("flow_pure_helpers", """
import [ io: "std/core/io", "std/core/string", wf: "std/core/flow" ];
let inc = lmb (x<int>)<int> { x + 1 };
let dbl = lmb (x<int>)<int> { x * 2 };
let main = lmb ()<int> {
  let p = flow<int>[ inc, "double": dbl ];
  let names = wf.pure_names(p);
  let tr = wf.pure_run_trace(p, 4);
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}\\n",
    [wf.pure_len(p), string.join(names, ","), tr.res, string.join(tr.ran, ">")]));
  0
};
export main;
""", 0, want_out="OK:2|inc,double|10|inc>double\n", run_it=True)

        check("infer_ctx_result_option", """
import [ io: "std/core/io", "std/core/string", "std/core/result", "std/core/option", "std/core/vec" ];
let half = lmb (x<int>)<Result<int, str>> {
  if x % 2 == 1 { return result.err("odd") };
  result.ok(x / 2)
};
let limit = lmb (x<int>)<Result<int, str>> {
  if x > 50 { result.err("big") } else { result.ok(x) }
};
let find = lmb (x<int>)<Option<int>> {
  if x < 0 { option.none() } else { option.some(x) }
};
let main = lmb ()<int> {
  let a<Result<int, str>> = result.ok(1);
  let b<Result<int, str>> = result.err("bad");
  var c<Option<str>> = option.none();
  c = option.some("hi");
  let w = flow<int, str>[ lmb (x<int>)<int> { x + 2 }, limit ];
  let r1 = 3 |> w;
  let r2 = 60 |> w;
  let opts<vec<Option<int>>> = vec.new();
  vec.push(opts, option.none());
  vec.push(opts, option.some(4));
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}|{}|{}|{}|{}\\n",
    [result.unwrap_or(a, 0), result.is_err(b), option.unwrap_or(c, "-"),
     result.unwrap_or(half(8), -1), result.is_err(half(3)),
     option.unwrap_or(find(-1), 7),
     result.unwrap_or(r1, -1), result.is_err(r2)]));
  0
};
export main;
""", 0, want_out="OK:1|1|hi|4|1|7|5|1\n", run_it=True)

        check("flow_pure_inline", """
import [ io: "std/core/io", "std/core/string", "std/core/vec" ];
let inc = lmb (x<int>)<int> { x + 1 };
let dbl = lmb (x<int>)<int> { x * 2 };
let main = lmb ()<int> {
  let a<int> = 3 |> flow<int>[ inc, dbl ];
  let b<int> = 5 |> flow<int>[ lmb (x<int>)<int> { x + 2 }, lmb (x<int>)<int> { x * 3 } ];
  let c<int> = 9 |> flow<int>[];
  let log<vec<str>> = vec.new();
  let hk = lmb (nm<str>, v<int>)<null> { vec.push(log, nm); null };
  let d<int> = 3 |> flow<int>[ on: hk, inc, dbl ];
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}|{}\\n", [a, b, c, d, vec.len(log)]));
  0
};
export main;
""", 0, want_out="OK:8|21|9|8|2\n", run_it=True)

        check("for_range_and_short", """
import [ io: "std/core/io", "std/core/string", "std/core/vec" ];
let main = lmb ()<int> {
  var s1 = 0;
  for x in [1, 2, 3, 4] { s1 = s1 + x };
  let r1<vec<int>> = vec.new();
  for i in 0..5 { vec.push(r1, i) };
  let r2<vec<int>> = vec.new();
  for i in 0..10:2 { vec.push(r2, i) };
  let r3<vec<int>> = vec.new();
  for i in 0..10:-3 { vec.push(r3, i) };
  var zc = 0;
  for i in 0..10:0 { zc = zc + 1 };
  for i in 5..5 { zc = zc + 1 };
  for i in 5..2 { zc = zc + 1 };
  let r4<vec<int>> = vec.new();
  for var i in 0..10 {
    if i % 2 == 0 { continue };
    if i == 7 { break };
    vec.push(r4, i)
  };
  let a = 1;
  let b = 8;
  let st = 3;
  var s2 = 0;
  for i<int> in a..b:st { s2 = s2 + i };
  let fmt_vec = lmb (v<vec<int>>)<str> {
    let parts<vec<str>> = vec.new();
    for x in vec.to_array(v) { vec.push(parts, string.to_string(x)) };
    string.join(vec.to_array(parts), ",")
  };
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}|{}|{}|{}\\n",
    [s1, fmt_vec(r1), fmt_vec(r2), fmt_vec(r3), zc, fmt_vec(r4), s2]));
  0
};
export main;
""", 0, want_out="OK:10|0,1,2,3,4|0,2,4,6,8|9,6,3,0|0|1,3,5|12\n", run_it=True)

        check("for_indexed", """
import [ io: "std/core/io", "std/core/string", "std/core/vec" ];
let main = lmb ()<int> {
  let p1<vec<str>> = vec.new();
  for i, x in ["a", "b", "c"] {
    vec.push(p1, string.format("{}:{}", [i, x]))
  };
  let p2<vec<str>> = vec.new();
  for i, v in 0..10:3 {
    vec.push(p2, string.format("{}:{}", [i, v]))
  };
  let p3<vec<str>> = vec.new();
  for i, v in 0..10:-3 {
    vec.push(p3, string.format("{}:{}", [i, v]))
  };
  let p4<vec<str>> = vec.new();
  for i, var x in [10, 20, 30, 40] {
    if i == 1 { continue };
    if i == 3 { break };
    x = x + i;
    vec.push(p4, string.format("{}:{}", [i, x]))
  };
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}\\n",
    [string.join(vec.to_array(p1), ","),
     string.join(vec.to_array(p2), ","),
     string.join(vec.to_array(p3), ","),
     string.join(vec.to_array(p4), ",")]));
  0
};
export main;
""", 0, want_out="OK:0:a,1:b,2:c|0:0,1:3,2:6,3:9|0:9,1:6,2:3,3:0|0:10,2:32\n", run_it=True)

        check("sink_op", """
import [ io: "std/core/io", "std/core/string", "std/core/vec", "std/core/set", wf: "std/core/flow" ];
let MyBuf<type> = record[ total: int, count: int ];
let Sink = trait[ push: fn(Self, int)<Self> ];
let Sink<MyBuf> = impl[
  push: lmb (self<MyBuf>, x<int>)<MyBuf> {
    self.total = self.total + x;
    self.count = self.count + 1;
    self
  },
];
let inc = lmb (x<int>)<int> { x + 1 };
let dbl = lmb (x<int>)<int> { x * 2 };
let main = lmb ()<int> {
  let xs<vec<int>> = vec.new();
  xs <| 1 <| 2 <| 10 |> inc |> dbl;
  let ss<map<str, int>> = set.new();
  ss <| "a" <| "b" <| "a";
  let w = wf.pure_new<int>();
  w <| inc <| dbl;
  let fv<int> = 3 |> w;
  let buf<MyBuf> = record[ total: 0, count: 0 ];
  buf <| 5 <| 10 <| 3 |> inc;
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}|{}|{}\\n",
    [vec.len(xs), vec.get(xs, 2), set.len(ss), fv, buf.total, buf.count]));
  0
};
export main;
""", 0, want_out="OK:3|22|2|8|19|3\n", run_it=True)

        check("bad_sink_not_impl", """
let main = lmb ()<int> {
  let x<int> = 1;
  x <| 2;
  0
};
export main;
""", 1, want_err="does not implement Sink for '<|'")

        check("bad_sink_item_type", """
import "std/core/vec";
let main = lmb ()<int> {
  let xs<vec<int>> = vec.new();
  xs <| "oops";
  0
};
export main;
""", 1, want_err="vec '<|' item (int vs str)")

        check("sink_stream", """
import [ io: "std/core/io", "std/core/string", "std/core/sink", "std/core/vec" ];
let main = lmb ()<int> {
  io.stdout <| "count=" <| 42 |> string.to_string <| "\\n";
  let xs<vec<int>> = vec.new();
  sink.push_vec(xs, 7);
  io.stdout <| "v=" <| vec.get(xs, 0) |> string.to_string <| "\\n";
  0
};
export main;
""", 0, want_out="count=42\nv=7\n", run_it=True)

        check("generic_trait", """
import [ io: "std/core/io", "std/core/string" ];
let Sink<Item> = trait[
  push: fn(Self, Item)<Self>,
];
let MyBuf<type> = record[ total: int, count: int ];
let Sink<MyBuf, int> = impl[
  push: lmb (self<MyBuf>, x<int>)<MyBuf> {
    self.total = self.total + x;
    self.count = self.count + 1;
    self
  },
];
let Convert<Out> = trait[
  into: fn(Self)<Out>,
];
let Convert<MyBuf, str> = impl[
  into: lmb (self<MyBuf>)<str> {
    string.format("{}/{}", [self.total, self.count])
  },
];
let main = lmb ()<int> {
  let buf<MyBuf> = record[ total: 0, count: 0 ];
  buf <| 10 <| 25 <| 5;
  io.write(io.stdout, string.format("OK:{}\\n", [buf.into()]));
  0
};
export main;
""", 0, want_out="OK:40/3\n", run_it=True)

        check("bad_generic_trait_arity", """
let Sink<Item> = trait[
  push: fn(Self, Item)<Self>,
];
let MyBuf<type> = record[ total: int ];
let Sink<MyBuf> = impl[
  push: lmb (self<MyBuf>, x<int>)<MyBuf> { self },
];
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="trait 'Sink' expects 1 type argument(s), got 0")

        check("generic_impl_specialization", """
import [ io: "std/core/io", "std/core/string", opt: "std/core/option" ];
let Show = trait[ show: fn(Self)<str> ];
let Show<T> = impl[ show: lmb (x<T>)<str> { "any" } ];
let Show<Option<T: Show>> = impl[
  show: lmb (o<Option<T>>)<str> {
    if opt.is_some(o) { "some(?)" } else { "none" }
  },
];
let Show<int> = impl[ show: lmb (x<int>)<str> { string.format("int({})", [x]) } ];
let Point<type> = record[ x: int, y: int ];
let Show<Point> = impl[ show: lmb (p<Point>)<str> { string.format("P({},{})", [p.x, p.y]) } ];
let main = lmb ()<int> {
  let n<int> = 42;
  let s<str> = "hi";
  let p<Point> = record[ x: 3, y: 4 ];
  let o1<Option<int>> = opt.some(7);
  let o2<Option<int>> = opt.none();
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}|{}\\n", [
    n.show(), s.show(), p.show(), o1.show(), o2.show()
  ]));
  0
};
export main;
""", 0, want_out="OK:int(42)|any|P(3,4)|some(?)|none\n", run_it=True)

        check("bad_impl_uses_record", """
let Point<type> = record[ x: int, y: int ];
let Show = trait[ show: fn(Self)<str> ];
let Show<Point> = record[
  show: lmb (p<Point>)<str> { "p" },
];
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="must use 'impl[...]', not 'record[...]'")

        check("bad_impl_bound_unsatisfied", """
import [ opt: "std/core/option" ];
let Tag = trait[ tag: fn(Self)<str> ];
let Tag<int> = impl[ tag: lmb (x<int>)<str> { "i" } ];
let Tag<Option<T: Tag>> = impl[ tag: lmb (o<Option<T>>)<str> { "o" } ];
let main = lmb ()<int> {
  let bad<Option<str>> = opt.some("x");
  bad.tag();
  0
};
export main;
""", 1, want_err="has no field 'tag'")

        check("cohesive_record", """
import [ io: "std/core/io", "std/core/string" ];
let Show = trait[ show: fn(Self)<str> ];
let Sink<Item> = trait[ push: fn(Self, Item)<Self> ];
let Point<type> = record[
  x: int,
  y: int,
  new: lmb (x<int>, y<int>)<Point> { record[ x: x, y: y ] },
  dist2: lmb (self)<int> { self.x * self.x + self.y * self.y },
  Show: impl[
    show: lmb (self)<str> { string.format("({},{})", [self.x, self.y]) },
  ],
  Sink<int>: impl[
    push: lmb (self, v<int>)<Point> {
      self.x = self.x + v;
      self
    },
  ],
];
let main = lmb ()<int> {
  let p = Point.new(3, 4);
  let d = p.dist2();
  let s1 = p.show();
  let s2 = Show<Point>.show(p);
  p <| 2 <| 5;
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}\\n", [d, s1, s2, p.show()]));
  0
};
export main;
""", 0, want_out="OK:25|(3,4)|(3,4)|(10,4)\n", run_it=True)

        check("bad_cohesive_dup_method", """
let P<type> = record[
  x: int,
  f: lmb (self)<int> { self.x },
  f: lmb (self)<int> { self.x + 1 },
];
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="duplicate method 'f'")

        check("bad_cohesive_missing_trait_method", """
let Show = trait[ show: fn(Self)<str>, tag: fn(Self)<int> ];
let P<type> = record[
  x: int,
  Show: impl[
    show: lmb (self)<str> { "p" },
  ],
];
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="missing trait method 'tag'")

        check("record_width_subtyping", """
import [ io: "std/core/io", "std/core/string" ];
let Man<type> = record[ age: int, name: str ];
let BigMan<type> = record[ age: int, name: str, pop: int ];
let show_man = lmb (m<Man>)<str> { string.format("{}:{}", [m.name, m.age]) };
let main = lmb ()<int> {
  let full<BigMan> = record[ age: 10, name: "John", pop: 123 ];
  let m<Man> = full;
  io.say(string.format("{}|{}", [show_man(full), show_man(m)]));
  0
};
export main;
""", 0, want_out="John:10|John:10\n", run_it=True)

        check("bad_record_literal_extra_field", """
let Man<type> = record[ age: int, name: str ];
let main = lmb ()<int> {
  let m<Man> = record[ age: 10, name: "John", pop: 123 ];
  0
};
export main;
""", 1, want_err="has extra field 'pop'")

        check("bad_record_width_narrow_missing", """
let Man<type> = record[ age: int, name: str ];
let BigMan<type> = record[ age: int, name: str, pop: int ];
let main = lmb ()<int> {
  let m<Man> = record[ age: 10, name: "John" ];
  let bad<BigMan> = m;
  0
};
export main;
""", 1, want_err="mismatch")

        check("bad_parse_before_entry_check", """
import "std/core/io";
let Man<type> = record[
  age: int,
  name: str,
  show: lmb(self){io.say(self.name}
];
let main = lmb()<int> { 0 };
export main;
""", 1, want_err="expected ')' or ','")

        check("vec_combinators", """
import [ io: "std/core/io", "std/core/string", "std/core/vec", "std/core/option" ];
let main = lmb ()<int> {
  let xs<vec<int>> = vec.from_arr([-2, 1, 2, 3, 4, 5]);
  let total = xs
    |> vec.filter(lmb (x) { x > 0 })
    |> vec.map_vec(lmb (x) { x * 2 })
    |> vec.take(3)
    |> vec.fold(0, lmb (acc, x) { acc + x });
  let rest = xs |> vec.skip(4) |> vec.fold(0, lmb (acc, x) { acc + x });
  let found = xs |> vec.find(lmb (x) { x > 3 });
  let ys<vec<str>> = vec.from_arr(["a", "b"]);
  let zs = vec.zip(xs, ys);
  io.write(io.stdout, string.format("OK:{}|{}|{}|{}|{}\\n",
    [total, rest, option.unwrap_or(found, -1), vec.len(zs), vec.get(zs, 1).second]));
  0
};
export main;
""", 0, want_out="OK:12|9|4|2|b\n", run_it=True)

        check("main_exit_code", """
let main = lmb ()<int> { 42 };
export main;
""", 42, run_it=True)

        check("meta_type_lowercase", """
import [ io: "std/core/io", "std/core/string" ];
let user_id<type> = int;
let numeric<type> = <int, float>;
let point<type> = record[ x: int, y: int ];
let box<T><type> = record[ val: T ];
let show<trait> = trait[
  render: fn(Self)<str>,
];
let show<point><impl> = impl[
  render: lmb (self)<str> { string.format("({},{})", [self.x, self.y]) },
];
let add_num = lmb<T: numeric>(a<T>, b<T>)<T> { a + b };
let main = lmb ()<int> {
  let uid<user_id> = 7;
  let p<point> = record[ x: 3, y: 4 ];
  let b<box<int>> = record[ val: add_num(uid, 5) ];
  io.write(io.stdout, string.format("OK:{}|{}\\n", [p.render(), b.val]));
  0
};
export main;
""", 0, want_out="OK:(3,4)|12\n", run_it=True)

        check("bad_meta_type_var", """
var x<type> = int;
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="only allowed on top-level 'let'")

        check("bad_meta_type_non_type_rhs", """
let x<type> = 1;
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="expected a type expression after '<type>'")

        check("bad_meta_type_local", """
let main = lmb ()<int> {
  let x<type> = int;
  0
};
export main;
""", 1, want_err="only allowed on top-level 'let'")

        check("bad_meta_type_runtime", """
let f = lmb (x<type>)<int> { 0 };
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="declaration meta-annotation")

        check("bad_record_call_extra_field", """
let Man<type> = record[ age: int, name: str ];
let show_man = lmb (m<Man>)<int> { m.age };
let main = lmb ()<int> {
  show_man(record[ age: 10, name: "John", pop: 123 ])
};
export main;
""", 1, want_err="extra field 'pop'")

        check("bad_record_return_extra_field", """
let Man<type> = record[ age: int, name: str ];
let make_man = lmb ()<Man> {
  return record[ age: 10, name: "John", pop: 123 ];
};
let main = lmb ()<int> {
  let m = make_man();
  m.age
};
export main;
""", 1, want_err="extra field 'pop'")

        check("generic_impl_bounded_monomorph", """
import [ io: "std/core/io", "std/core/string", "std/core/option" ];
let Show = trait[
  show: fn(Self)<str>,
];
let Show<int> = impl[
  show: lmb (self)<str> { string.format("int({})", [self]) },
];
let Show<str> = impl[
  show: lmb (self)<str> { string.format("str({})", [self]) },
];
let Show<Option<T: Show>> = impl[
  show: lmb (self)<str> {
    if option.is_none(self) { "none" }
    else {
      let v = option.unwrap(self);
      string.format("some({})", [v.show()])
    }
  },
];
let main = lmb ()<int> {
  let a<Option<int>> = option.some(42);
  let b<Option<int>> = option.none();
  let c<Option<str>> = option.some("hi");
  io.write(io.stdout, string.format("OK:{}|{}|{}\\n", [a.show(), b.show(), c.show()]));
  0
};
export main;
""", 0, want_out="OK:some(int(42))|none|some(str(hi))\n", run_it=True)

        check("io_stream_pure_trait", """
import [ io: "std/core/io", "std/core/string" ];
let main = lmb ()<int> {
  io.stdout <| "S:" <| string.to_string(io.STDIN_FD) <| "," <| string.to_string(io.STDOUT_FD) <| "," <| string.to_string(io.STDERR_FD) <| "\\n";
  0
};
export main;
""", 0, want_out="S:0,1,2\n", run_it=True)

        check("source_sink_pipeline", """
import [
  io: "std/core/io",
  src: "std/core/source",
  "std/core/string",
  "std/core/vec",
  "std/core/option",
];
let inc = lmb (x<int>)<int> { x + 1 };
let dbl = lmb (x<int>)<int> { x * 2 };
let main = lmb ()<int> {
  let r = src.range_step(0, 6, 2) |> src.collect_int;
  let vs = src.from_vec(r);
  let v0 = src.next_vec(vs);
  let as = src.from_arr([10, 20]);
  let a0 = src.next_arr(as);
  let ss = src.from_str("xy");
  let c0 = ss.next();
  let piped = 3 |> flow<int>[ inc, dbl ];
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}\\n", [
    vec.len(r),
    option.unwrap_or(v0, -1),
    option.unwrap_or(a0, -1),
    option.unwrap_or(c0, "?"),
    piped,
  ]);
  0
};
export main;
""", 0, want_out="OK:3|0|10|x|8\n", run_it=True)

        check("stdlib_path_cli_json", """
import [
  io: "std/core/io",
  "std/core/path",
  "std/core/cli",
  "std/core/json",
  "std/core/option",
  "std/core/result",
  "std/core/string",
];
let main = lmb ()<int> {
  let p = path.join("a/b/../c", "app.mud");
  let args = cli.parse(["run", "app.mud", "--release", "--out=bin/app"]);
  let parsed = json.parse("{\\"k\\":42,\\"ok\\":true,\\"arr\\":[1,2]}");
  var jtxt = "err";
  if result.is_ok(parsed) {
    let j = result.unwrap(parsed);
    jtxt = json.stringify(j)
  };
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}|{}|{}\\n", [
    p,
    path.dirname(p),
    path.basename(p),
    path.ext(p),
    cli.has_flag(args, "release"),
    cli.get_opt_or(args, "out", ""),
    jtxt,
  ]);
  0
};
export main;
""", 0, want_out='OK:a/c/app.mud|a/c|app.mud|.mud|1|bin/app|{"k":42,"ok":true,"arr":[1,2]}\n', run_it=True)

        check("stream_methods_and_pipe", """
import [ io: "std/core/io", "std/core/fs", "std/core/string" ];
let main = lmb ()<int> {
  "PIPE:" |> io.stdout.write;
  io.stdout.write("OK\\n");
  fs.write_file("build/tmp_stream_read.txt", "line1\\nline2\\n");
  let fd = io.open("build/tmp_stream_read.txt", 0, 0);
  let s = io.stream(fd);
  let all = s.read();
  io.close(fd);
  let fd2 = io.open("build/tmp_stream_read.txt", 0, 0);
  let s2 = io.stream(fd2);
  var lines = "";
  for line in s2 {
    lines = string.format("{}{},", [lines, line])
  };
  io.close(fd2);
  fs.remove_file("build/tmp_stream_read.txt");
  io.stdout <| string.format("READ:{}|LINES:{}\\n", [string.trim(all), lines]);
  0
};
export main;
""", 0, want_out="PIPE:OK\nREAD:line1\nline2|LINES:line1,line2,\n", run_it=True)

        check("for_source_trait", """
import [ io: "std/core/io", "std/core/option", "std/core/string" ];
let Source<Item> = trait[
  next: fn(Self)<Option<Item>>,
];
let Range<type> = record[
  cur: int,
  end: int,
  new: lmb (a<int>, b<int>)<Range> { record[ cur: a, end: b ] },
  Source<int>: impl[
    next: lmb (self)<Option<int>> {
      if self.cur >= self.end { return option.none() };
      let v = self.cur;
      self.cur = self.cur + 1;
      option.some(v)
    },
  ],
];
let main = lmb ()<int> {
  var sum = 0;
  for x in Range.new(0, 3) {
    sum = sum + x
  };
  var idx_sum = 0;
  for i, x in Range.new(10, 13) {
    idx_sum = idx_sum + i * 100 + x
  };
  io.stdout <| string.format("OK:{}|{}\\n", [sum, idx_sum]);
  0
};
export main;
""", 0, want_out="OK:3|333\n", run_it=True)

        check("bad_undeclared_type_and_impl", """
let man<type> = record[ age: int, name: str ];
let woman<type> = record[ age: int, name: str ];
let show_trait = trait[ show: fn(Self)<null> ];
let show_trait<Woman> = impl[
  show: lmb (self)<null> { null },
];
let main = lmb ()<int> {
  let m = record[ age: 10, name: "John", pop: 1 ];
  let bad<Man> = m;
  0
};
export main;
""", 1, want_err="unknown type")

        check("match_bracket_and_guard", """
import [ io: "std/core/io", "std/core/string" ];
let main = lmb ()<int> {
  let xs<arr<int>> = [1, 2, 3];
  let s = match xs[0] [
    1: "a",
    _: "b",
  ];
  let x = 5;
  let g = match x [
    _ if x > 0: 1,
    _: 0,
  ];
  io.stdout <| string.format("OK:{}|{}\\n", [s, g]);
  0
};
export main;
""", 0, want_out="OK:a|1\n", run_it=True)

        check("enum_bracket_and_exhaustive", """
import [ io: "std/core/io", "std/core/string" ];
enum BoxOpt<T> [
  None = 0 [ ],
  Some = 1 [ val: T ],
]
let get_or = lmb (o<BoxOpt<int>>, d<int>)<int> {
  match o [
    0: d,
    1: if o.k == 1 { o.val } else { d },
  ]
};
let main = lmb ()<int> {
  let a<BoxOpt<int>> = record[ k: 1, val: 9 ];
  let b<BoxOpt<int>> = record[ k: 0 ];
  io.stdout <| string.format("OK:{}|{}\\n", [get_or(a, -1), get_or(b, 7)]);
  0
};
export main;
""", 0, want_out="OK:9|7\n", run_it=True)

        check("fn_angle_return_nested", """
import [ io: "std/core/io", "std/core/string" ];
let apply = lmb (f<fn(int, str)<int>>, a<int>, b<str>)<int> { f(a, b) };
let apply2 = lmb (h<fn(fn(int)<str>)<int>>, g<fn(int)<str>>)<int> { h(g) };
let main = lmb ()<int> {
  let r1 = apply(lmb (n<int>, s<str>)<int> { n + 1 }, 4, "x");
  let r2 = apply2(lmb (g<fn(int)<str>>)<int> { 10 }, lmb (n<int>)<str> { "ok" });
  io.stdout <| string.format("OK:{}|{}\\n", [r1, r2]);
  0
};
export main;
""", 0, want_out="OK:5|10\n", run_it=True)

        check("bad_old_match_brace", """
let main = lmb ()<int> {
  let x = 1;
  match x {
    1: 1,
    _: 0,
  }
};
export main;
""", 1, want_err="match")

        check("bad_old_enum_brace", """
enum OldE {
  A = 0 { },
}
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="[")

        check("bad_old_fn_arrow", """
let f = lmb (g<fn(int) -> int>)<int> { g(1) };
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="<")

        check("discard_binding_let_param_for", """
import [ io: "std/core/io", "std/core/string", "std/core/option", "std/core/source" ];

let _ = 1;
let _ = "ignored"; let _ = 2;

let pick_last = lmb (_, y<int>)<int> { y };
let pick_mid = lmb (_<int>, y<int>, _<str>)<int> { y };

let counter_src<type> = record[
  cur: int,
  end: int,
  Source<int>: impl[
    next: lmb (self)<Option<int>> {
      if self.cur >= self.end { return option.none<int>() };
      let v = self.cur;
      self.cur = self.cur + 1;
      option.some<int>(v)
    },
  ],
];

let main = lmb ()<int> {
  let _ = 10;
  let _ = "again";
  let a = pick_last(99, 7);
  let b = pick_mid(1, 5, "x");
  var c = 0;
  for _ in 0..3 { c = c + 1 };
  let xs = [10, 20, 30];
  var s = 0;
  for _, x in xs { s = s + x };
  var idx_sum = 0;
  for i, _ in xs { idx_sum = idx_sum + i };
  var sc = 0;
  let cs<counter_src> = record[ cur: 0, end: 4 ];
  for _ in cs { sc = sc + 1 };
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}|{}\\n", [a, b, c, s, idx_sum, sc]);
  0
};
export main;
""", 0, want_out="OK:7|5|3|60|3|4\n", run_it=True)

        check("bad_discard_read_expr", """
let main = lmb ()<int> {
  let _ = 1;
  _
};
export main;
""", 1, want_err="wildcard pattern")

        check("bad_discard_var_let", """
let main = lmb ()<int> {
  var _ = 1;
  0
};
export main;
""", 1, want_err="mutable")

        check("bad_discard_var_param", """
let f = lmb (var _)<int> { 0 };
let main = lmb ()<int> { f(1) };
export main;
""", 1, want_err="mutable")

        check("bad_discard_var_for", """
let main = lmb ()<int> {
  for var _ in 0..3 {
  };
  0
};
export main;
""", 1, want_err="mutable")

        check("flow_io_bound_steps_and_short_circuit", """
import [ io: "std/core/io", "std/core/string", "std/core/vec", "std/core/option", "std/core/result", flow: "std/core/flow" ];

let job_ctx<type> = record[
  raw: Option<str>,
  out: Option<str>,
  fail: int,
];

let io_h<type> = record[
  read: fn()<Option<str>>,
  write: fn(str)<null>,
];

let main = lmb ()<int> {
  let inbox<vec<str>> = vec.new();
  vec.push(inbox, "alpha");
  vec.push(inbox, "beta");
  var pos = 0;
  let outbox<vec<str>> = vec.new();

  let reader = lmb ()<Option<str>> {
    if pos >= vec.len(inbox) { return option.none<str>() };
    let v = vec.get(inbox, pos);
    pos = pos + 1;
    option.some<str>(v)
  };
  let writer = lmb (s<str>)<null> {
    vec.push(outbox, s);
    null
  };

  let init_r = lmb ()<Option<str>> { option.none<str>() };
  let init_w = lmb (_<str>)<null> { null };
  let wf = flow.io_new<job_ctx, str, str, str>(init_r, init_w);
  let _ = flow.io_step<job_ctx, str, str, str>(wf, "read", lmb (ctx<job_ctx>, h<io_h>)<Result<job_ctx, str>> {
    let rf = h.read;
    let m = rf();
    if option.is_none(m) == 1 { return result.err<job_ctx, str>("eof") };
    result.ok<job_ctx, str>(record[ raw: m, out: option.none<str>(), fail: ctx.fail ])
  });
  let _ = flow.io_step<job_ctx, str, str, str>(wf, "transform", lmb (ctx<job_ctx>, _)<Result<job_ctx, str>> {
    if ctx.fail != 0 { return result.err<job_ctx, str>("boom") };
    let v = option.unwrap(ctx.raw);
    result.ok<job_ctx, str>(record[ raw: option.none<str>(), out: option.some<str>(string.format("{}!", [v])), fail: ctx.fail ])
  });
  let _ = flow.io_step<job_ctx, str, str, str>(wf, "write", lmb (ctx<job_ctx>, h<io_h>)<Result<job_ctx, str>> {
    if option.is_some(ctx.out) == 1 {
      let wf_fn = h.write;
      wf_fn(option.unwrap(ctx.out))
    };
    result.ok<job_ctx, str>(record[ raw: option.none<str>(), out: option.none<str>(), fail: ctx.fail ])
  });

  let bound = flow.bind_out<job_ctx, str, str, str>(flow.bind_in<job_ctx, str, str, str>(wf, reader), writer);
  let r1 = flow.io_run<job_ctx, str, str, str>(bound, record[ raw: option.none<str>(), out: option.none<str>(), fail: 0 ]);
  let tr2 = flow.io_run_trace<job_ctx, str, str, str>(bound, record[ raw: option.none<str>(), out: option.none<str>(), fail: 1 ]);
  let ok1 = result.is_ok(r1);
  let err2 = result.is_err(tr2.res);
  let out0 = vec.get(outbox, 0);
  let outn = vec.len(outbox);
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}\\n", [ok1, err2, tr2.failed_at, out0, outn]);
  0
};
export main;
""", 0, want_out="OK:1|1|transform|alpha!|1\n", run_it=True)

        check("wire_fifo_and_sink", """
import [ io: "std/core/io", "std/core/string", "std/core/option", wire: "std/core/wire" ];
let main = lmb ()<int> {
  let w<wire<str>> = wire.new();
  w <| "a" <| "b";
  let p1 = option.unwrap(wire.next(w));
  let p2 = option.unwrap(wire.next(w));
  let e = option.is_none(wire.next(w));
  io.stdout <| string.format("OK:{}|{}|{}\\n", [p1, p2, e]);
  0
};
export main;
""", 0, want_out="OK:a|b|1\n", run_it=True)

        check("err_sugar_bang_ok_coalesce", """
import [ io: "std/core/io", "std/core/string", "std/core/option", "std/core/result" ];
let parse_pos = lmb (x<int>)<int!str> {
  if x <= 0 { return err("nonpos") };
  x + 1
};
let use_coalesce = lmb (o<Option<int>>, r<int!str>, n<str?>)<str> {
  let a = o ?? 10;
  let b = r ?? 20;
  let c = n ?? "none";
  string.format("{}|{}|{}", [a, b, c])
};
let unwrap_or_ret = lmb (o<Option<int>>)<int!str> {
  let v = o ?? return err("eof");
  v * 2
};
let main = lmb ()<int> {
  let r1 = parse_pos(5);
  let r2 = parse_pos(-1);
  let s = use_coalesce(option.none<int>(), result.err<int, str>("bad"), null);
  let r3 = unwrap_or_ret(option.some<int>(3));
  let r4 = unwrap_or_ret(option.none<int>());
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}\\n", [
    result.unwrap(r1),
    result.unwrap_err(r2),
    s,
    result.unwrap(r3),
    result.unwrap_err(r4),
  ]);
  0
};
export main;
""", 0, want_out="OK:6|nonpos|10|20|none|6|eof\n", run_it=True)

        check("bad_coalesce_err_without_return", """
import [ "std/core/option" ];
let f = lmb (o<Option<str>>)<str!str> {
  let x = o ?? err("eof");
  x
};
let main = lmb ()<int> { 0 };
export main;
""", 1, want_err="type mismatch")

        check("bad_step_call_outside_flow", """
let double = step (x<int>)<int!str> { x * 2 };
let main = lmb ()<int> {
  let _ = double(3);
  0
};
export main;
""", 1, want_err="cannot be called directly outside a 'flow' block")

        check("flow_block_orchestration", """
import [ io: "std/core/io", "std/core/string", "std/core/option", "std/core/result", "std/core/vec", wire: "std/core/wire" ];

let fetch = step (src<wire<str>>)<str!str> {
  let line = wire.next(src) ?? return err("eof");
  line
};
let validate = step (s<str>)<str!str> {
  string.format("[{}]", [s])
};
let emit_fast = step (s<str>)<str!str> {
  string.format("FAST:{}", [s])
};
let emit_strict = step (s<str>)<str!str> {
  string.format("STRICT:{}", [s])
};
let flush_log = step (buf<wire<str>>)<str!str> {
  let v = wire.next(buf) ?? return err("no_log");
  string.format("LOG:{}", [v])
};
let main = lmb ()<int> {
  let inbox<wire<str>> = wire.new();
  inbox <| "hello";
  let audit_buf<wire<str>> = wire.new();
  let out_buf<wire<str>> = wire.new();
  let log_buf<wire<str>> = wire.new();
  let hooks<vec<str>> = vec.new();
  let trace = lmb (name<str>)<null> {
    vec.push(hooks, name);
    null
  };
  let strict = 0;
  let sub_flow = flow<str> {
    inbox -> fetch -> -;
    - -> emit_strict -> out_buf;
  };
  let job = flow<str> {
    hook trace;
    inbox -> fetch -> -;
    - -> validate -> -, audit_buf;
    if strict == 1 {
      sub_flow;
    } else {
      - -> emit_fast -> out_buf;
    };
    audit_buf -> flush_log -> log_buf;
  };
  let res = job();
  let o1 = option.unwrap(wire.next(out_buf));
  let l1 = option.unwrap(wire.next(log_buf));
  io.stdout <| string.format("OK:{}|{}|{}|{}\\n", [result.is_ok(res), o1, l1, vec.len(hooks)]);
  0
};
export main;
""", 0, want_out="OK:1|FAST:[hello]|LOG:[hello]|4\n", run_it=True)

        check("prim_widths_and_casts", """
import [ io: "std/core/io", "std/core/string" ];
let main = lmb ()<int> {
  let a<i8> = 128<i8>;
  let b<u8> = 256<u8>;
  let c<i16> = 32768<i16>;
  let d<u16> = 65536<u16>;
  let e<i64> = 42;
  let f<int> = e;
  let g<u64> = 7;
  let h<uint> = g;
  let i3<i32> = 2147483648<i32>;
  let big<i64> = 9223372036854775807;
  let ub<u32> = 100<u32>;
  let iz<isize> = -5<isize>;
  let uz<usize> = 9<usize>;
  let f3<f32> = 1.5;
  let f6<f64> = 2.5;
  let fl<float> = f6;
  let t<bool> = true;
  let fa<bool> = false;
  let ch<char> = 65<char>;
  let bi = if t { 1 } else { 0 };
  let bf = if fa { 1 } else { 0 };
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}\\n", [
    a<int>, b<int>, c<int>, d<int>, f, h<int>, i3<int>, big, ub<int>, iz<int>, uz<int>,
    f3<float>, fl, bi * 10 + bf, ch<int>
  ]);
  0
};
export main;
""", 0, want_out="OK:-128|0|-32768|0|42|7|-2147483648|9223372036854775807|100|-5|9|1.5|2.5|10|65\n", run_it=True)

        check("bad_prim_i32_to_i64", """
let main = lmb ()<int> {
  let a<i32> = 1;
  let b<i64> = a;
  0
};
export main;
""", 1, want_err="type mismatch")

        check("bad_prim_i32_to_u32", """
let main = lmb ()<int> {
  let a<i32> = 1;
  let b<u32> = a;
  0
};
export main;
""", 1, want_err="type mismatch")

        check("bad_prim_f64_to_f32", """
let main = lmb ()<int> {
  let a<f64> = 1.0;
  let b<f32> = a;
  0
};
export main;
""", 1, want_err="type mismatch")

        check("bad_prim_int_to_bool", """
let main = lmb ()<int> {
  let a<int> = 1;
  let b<bool> = a;
  0
};
export main;
""", 1, want_err="type mismatch")

        check("bytes_binary_ops", """
import [ io: "std/core/io", "std/core/string", bytes: "std/core/bytes" ];
let main = lmb ()<int> {
  let b = bytes.new(24);
  bytes.write_u16_le(b, 0, 0x1234);
  bytes.write_u16_be(b, 2, 0x1234);
  bytes.write_u32_le(b, 4, 0x11223344);
  bytes.write_u32_be(b, 8, 0x11223344);
  bytes.write_f32_le(b, 12, 1.5);
  bytes.write_f64_le(b, 16, 3.25);
  let h = bytes.to_hex(bytes.slice(b, 0, 4));
  let rt = bytes.from_hex(h);
  let r1 = bytes.read_u16_le(rt, 0);
  let r2 = bytes.read_u16_be(rt, 2);
  let r3 = bytes.read_u32_le(b, 4);
  let r4 = bytes.read_u32_be(b, 8);
  let f1 = bytes.read_f32_le(b, 12);
  let f2 = bytes.read_f64_le(b, 16);
  let c = bytes.concat(bytes.fill(2, 0xaa), bytes.fill(1, 0x0f));
  io.stdout <| string.format("OK:{}|{}|{}|{}|{}|{}|{}|{}|{}\\n", [
    h, r1, r2, r3, r4, f1, f2, bytes.to_hex(c), bytes.len(b)
  ]);
  0
};
export main;
""", 0, want_out="OK:34121234|4660|4660|287454020|287454020|1.5|3.25|aaaa0f|24\n", run_it=True)

    if fails:
        for f in fails:
            print("FAIL " + f)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
