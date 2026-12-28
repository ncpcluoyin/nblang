/* ==================================================================
 * nbrt_value.c - 值与原语：构造器、运算符、字符串/数字、type_of、match
 * ==================================================================
 *
 * 这些函数大多是 generate 代码直接调用的热路径入口；真正最热的那些
 * （nb_add / nb_lt / nb_eq / nb_at / nb_field / nb_int …）已经写成
 * runtime/nbrt.h 里的 static inline（09 §8 v3.33），本文件只剩没内联的
 * 部分与它们的共享辅助函数。
 *
 * 共享辅助（arena 分配、实参取值）由 nbrt_internal.h 声明、别处定义；
 * 本文件自己也定义了一组（nbx_str_copy / nbx_int_arg / …）供 io/ffi/data
 * 使用。
 * ================================================================== */

#include "nbrt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* -------------------------------------------------------------- *
 * 5. 类型名、构造器与内部小工具
 * -------------------------------------------------------------- */

/* <who>: want <want>, got <type>；who 为 NULL 时用 "value"。
 * 只在 tag 已确认不符时调用。 */
void nbx_want_tag(NbVal v, const char *want, const char *who) {
    nb_panic_fmt("%s: want %s, got %s",
                 who != NULL ? who : "value", want, nbx_tag_name(v.tag));
}

static NbStr *nbx_str_alloc(int64_t len) {
    NbStr *s;
    if (len < 0) nb_panic_msg("str: negative length");
    if ((uint64_t)len > (uint64_t)SIZE_MAX - sizeof(NbStr) - 1) nbx_oom();
    s = (NbStr *)nbx_arena_alloc_kind(NBX_GC_STR,
            sizeof(NbStr) + (size_t)len + 1);
    s->bytes = (char *)(s + 1);
    s->len = len;
    s->bytes[len] = '\0';
    return s;
}

static NbVal nbx_str_wrap(NbStr *s) {
    NbVal v;
    v.tag = NB_TAG_STR;
    v.u.p = s;
    return v;
}

/* 语言 str：**借用**传入字节（codegen 传静态字面量），不拷贝。 */
static NbStr nbx_empty_str = {NULL, 0};

NbVal nb_str(const char *bytes, int64_t len) {
    NbStr *s;
    NbVal v;

    if (len < 0) nb_panic_msg("str: negative length");
    if (len > 0 && bytes == NULL) nb_panic_msg("str: null data");
    if (len == 0) {
        v.tag = NB_TAG_STR;
        v.u.p = &nbx_empty_str;
        return v;
    }
    s = (NbStr *)nbx_arena_alloc_kind(NBX_GC_STR, sizeof(NbStr));
    s->bytes = (char *)bytes;
    s->len = len;
    v.tag = NB_TAG_STR;
    v.u.p = s;
    return v;
}

/* 把一段字节拷进 arena 再造成 str（用于栈上缓冲/外部内存）。 */
NbVal nbx_str_copy(const char *bytes, int64_t len) {
    NbStr *s;
    if (len < 0) nb_panic_msg("str: negative length");
    if (len > 0 && bytes == NULL) nb_panic_msg("str: null data");
    s = nbx_str_alloc(len);
    if (len > 0) memcpy(s->bytes, bytes, (size_t)len);
    return nbx_str_wrap(s);
}

/* 把一段字节拷进 arena 并补 NUL（路径/环境变量/FFI str 用）。 */
char *nbx_cstr_copy(const char *p, int64_t len, const char *who) {
    char *buf;

    if (len < 0) nb_panic_fmt("%s: negative length", who);
    if (len > 0 && p == NULL) nb_panic_fmt("%s: null data", who);
    if (len >= INT64_MAX) nbx_oom();
    buf = (char *)nbx_alloc_mul(len + 1, 1);
    if (len > 0) memcpy(buf, p, (size_t)len);
    buf[len] = '\0';
    return buf;
}

/* 原语绑定用 value 角色（02 §3）：类型检查在这里做，消息用语言层名字
 * （01 §9.5：不出现 nb_ 前缀）。 */
/* 需要 C 字符串（路径/环境变量）的 str 实参：含 NUL 会截断，panic
 * "embedded nul"（07 §4 的规则对 syscall 路径同样适用）。 */
char *nbx_cstr_arg(NbVal v, const char *who) {
    NbStr *s = nbx_str_arg(v, who);

    if (s->len > 0 && memchr(s->bytes, '\0', (size_t)s->len) != NULL)
        nb_panic_msg("embedded nul");
    return nbx_cstr_copy(s->bytes, s->len, who);
}

/* ASCII 空白（parse_float 的 trim 用）。 */
static int nbx_is_space(char c) {
    return c == ' ' || c == '\t' || c == '\n'
        || c == '\v' || c == '\f' || c == '\r';
}

/* -------------------------------------------------------------- *
 * 6. 运算符
 * -------------------------------------------------------------- */

/* is：只接受 arr/rec/function/handle/null；值类型出现即 panic
 * "is needs reference values"。null 只与 null 同一。 */
NbVal nb_is(NbVal a, NbVal b) {
    if ((a.tag == NB_TAG_NULL && b.tag == NB_TAG_STR)
        || (b.tag == NB_TAG_NULL && a.tag == NB_TAG_STR))
        return nb_int(0);
    if (!nbx_is_ref(a.tag) && a.tag != NB_TAG_NULL)
        nb_panic_msg("is needs reference values");
    if (!nbx_is_ref(b.tag) && b.tag != NB_TAG_NULL)
        nb_panic_msg("is needs reference values");
    if (a.tag == NB_TAG_NULL || b.tag == NB_TAG_NULL)
        return nb_int(a.tag == b.tag);
    return nb_int(a.u.p == b.u.p);
}

/* in：右侧必须是 arr，用 == 语义逐个比；否则 panic。 */
NbVal nb_in(NbVal a, NbVal b) {
    NbArr *arr;
    int64_t i;

    if (b.tag != NB_TAG_ARR)
        nb_panic_fmt("in: want arr, got %s", nbx_tag_name(b.tag));
    arr = (NbArr *)b.u.p;
    for (i = 0; i < arr->len; i++) {
        NbVal eq = nb_eq(arr->items[i], a);
        if (eq.u.i != 0) return nb_int(1);
    }
    return nb_int(0);
}


/* -------------------------------------------------------------- *
 * 11. 字符串/数字原语
 * -------------------------------------------------------------- */

/* join / join_n：元素必须都是 str；一次分配拼完。sep 走 value 角色，由这里
 * 查类型。join_n 只连接前 count 个元素（std/core/string 的 format 用它，
 * 省掉最终 array.slice 的数组分配）。 */
static NbVal nbx_join_count(NbVal arr, int64_t count, NbVal sepv) {
    NbArr *a = (NbArr *)arr.u.p;
    NbStr *seps;
    const char *sep;
    int64_t seplen;
    int64_t total = 0;
    int64_t i;

    seps = nbx_str_arg(sepv, "join");
    sep = seps->bytes;
    seplen = seps->len;

    for (i = 0; i < count; i++) {
        NbStr *s;
        if (a->items[i].tag != NB_TAG_STR)
            nb_panic_fmt("join: want str element, got %s",
                         nbx_tag_name(a->items[i].tag));
        s = (NbStr *)a->items[i].u.p;
        if (s->len > INT64_MAX - total) nbx_oom();
        total += s->len;
        if (i + 1 < count) {
            if (seplen > INT64_MAX - total) nbx_oom();
            total += seplen;
        }
    }

    {
        NbStr *outs = nbx_str_alloc(total);
        char *p = outs->bytes;
        for (i = 0; i < count; i++) {
            NbStr *s = (NbStr *)a->items[i].u.p;
            if (s->len > 0) {
                memcpy(p, s->bytes, (size_t)s->len);
                p += s->len;
            }
            if (i + 1 < count && seplen > 0) {
                memcpy(p, sep, (size_t)seplen);
                p += seplen;
            }
        }
        return nbx_str_wrap(outs);
    }
}

NbVal nb_join(NbVal arr, NbVal sepv) {
    if (arr.tag != NB_TAG_ARR)
        nb_panic_fmt("join: want arr, got %s", nbx_tag_name(arr.tag));
    return nbx_join_count(arr, ((NbArr *)arr.u.p)->len, sepv);
}

NbVal nb_join_n(NbVal arr, NbVal countv, NbVal sepv) {
    int64_t count;

    if (arr.tag != NB_TAG_ARR)
        nb_panic_fmt("join: want arr, got %s", nbx_tag_name(arr.tag));
    if (countv.tag != NB_TAG_INT)
        nb_panic_fmt("join: want int, got %s", nbx_tag_name(countv.tag));
    count = countv.u.i;
    if (count < 0 || count > ((NbArr *)arr.u.p)->len)
        nb_panic_msg("join: count out of range");
    return nbx_join_count(arr, count, sepv);
}

/* character：0..255 的一个字节。 */
static int64_t nbx_fmt_valid(const NbStr *tpl, int64_t argc, int64_t *out_count) {
    int64_t i = 0;
    int64_t count = 0;
    int64_t n = tpl->len;

    while (i < n) {
        unsigned char c = (unsigned char)tpl->bytes[i];
        if (c == 123) {
            if (i + 1 < n && tpl->bytes[i + 1] == 123) {
                i += 2;
            } else if (i + 1 < n && tpl->bytes[i + 1] == 125) {
                count++;
                i += 2;
            } else {
                return 0;
            }
        } else if (c == 125) {
            if (i + 1 < n && tpl->bytes[i + 1] == 125) {
                i += 2;
            } else {
                return 0;
            }
        } else {
            i++;
        }
    }
    if (out_count != NULL) *out_count = count;
    return count == argc;
}

NbVal nb_format_ok(NbVal tplv, NbVal argc_v) {
    if (tplv.tag != NB_TAG_STR || argc_v.tag != NB_TAG_INT) return nb_int(0);
    if (argc_v.u.i < 0) return nb_int(0);
    return nb_int(nbx_fmt_valid((NbStr *)tplv.u.p, argc_v.u.i, NULL));
}

NbVal nb_format_fast(NbVal tplv, NbVal argsv, NbVal argc_v) {
    NbStr *tpl;
    NbArr *args;
    int64_t argc;
    int64_t n;
    int64_t i;
    int64_t ai = 0;
    int64_t cap;
    char *buf;
    char *p;

    if (tplv.tag != NB_TAG_STR || argsv.tag != NB_TAG_ARR
        || argc_v.tag != NB_TAG_INT) return nb_null();
    tpl = (NbStr *)tplv.u.p;
    args = (NbArr *)argsv.u.p;
    argc = argc_v.u.i;
    if (argc < 0 || argc > args->len) return nb_null();
    n = tpl->len;
    if (n == 2 && tpl->bytes[0] == '{' && tpl->bytes[1] == '}') {
        if (argc != 1 || args->items[0].tag != NB_TAG_STR) return nb_null();
        return args->items[0];
    }
    {
        const char *fb = (const char *)memchr(tpl->bytes, '{', (size_t)n);
        const char *rb = (const char *)memchr(tpl->bytes, '}', (size_t)n);
        if (n == 0 || (fb == NULL && rb == NULL)) {
            if (argc != 0) return nb_null();
            return tplv;
        }
        if (fb != NULL && rb == fb + 1 && argc == 1
            && args->items[0].tag == NB_TAG_STR
            && memchr(fb + 2, '{', (size_t)(tpl->bytes + n - (fb + 2))) == NULL
            && memchr(fb + 2, '}', (size_t)(tpl->bytes + n - (fb + 2))) == NULL) {
            NbStr *as = (NbStr *)args->items[0].u.p;
            int64_t pre = (int64_t)(fb - tpl->bytes);
            int64_t suf = n - pre - 2;
            char *dst;
            char *q;
            if (as->len > INT64_MAX - n) nbx_oom();
            cap = pre + as->len + suf;
            {
                NbStr *rs = nbx_str_alloc(cap);
                dst = rs->bytes;
                q = dst;
                if (pre > 0) { memcpy(q, tpl->bytes, (size_t)pre); q += pre; }
                if (as->len > 0) { memcpy(q, as->bytes, (size_t)as->len); q += as->len; }
                if (suf > 0) memcpy(q, tpl->bytes + pre + 2, (size_t)suf);
                return nbx_str_wrap(rs);
            }
        }
        if (fb != NULL && rb == fb + 1 && argc == 2
            && args->items[0].tag == NB_TAG_STR
            && args->items[1].tag == NB_TAG_STR) {
            const char *rest = fb + 2;
            size_t rn = (size_t)(tpl->bytes + n - rest);
            const char *f2 = (const char *)memchr(rest, '{', rn);
            const char *r2 = (const char *)memchr(rest, '}', rn);
            if (f2 != NULL && r2 == f2 + 1
                && memchr(f2 + 2, '{', (size_t)(tpl->bytes + n - (f2 + 2))) == NULL
                && memchr(f2 + 2, '}', (size_t)(tpl->bytes + n - (f2 + 2))) == NULL) {
                NbStr *a0 = (NbStr *)args->items[0].u.p;
                NbStr *a1 = (NbStr *)args->items[1].u.p;
                int64_t pre = (int64_t)(fb - tpl->bytes);
                int64_t mid = (int64_t)(f2 - (fb + 2));
                int64_t suf = n - (int64_t)(f2 - tpl->bytes) - 2;
                int64_t tot;
                char *dst;
                char *q;
                if (a0->len > INT64_MAX - n || a1->len > INT64_MAX - n - a0->len)
                    nbx_oom();
                tot = pre + a0->len + mid + a1->len + suf;
                {
                    NbStr *rs = nbx_str_alloc(tot);
                    dst = rs->bytes;
                    q = dst;
                    if (pre > 0) { memcpy(q, tpl->bytes, (size_t)pre); q += pre; }
                    if (a0->len > 0) { memcpy(q, a0->bytes, (size_t)a0->len); q += a0->len; }
                    if (mid > 0) { memcpy(q, fb + 2, (size_t)mid); q += mid; }
                    if (a1->len > 0) { memcpy(q, a1->bytes, (size_t)a1->len); q += a1->len; }
                    if (suf > 0) memcpy(q, f2 + 2, (size_t)suf);
                    return nbx_str_wrap(rs);
                }
            }
        }
    }
    cap = n;
    for (i = 0; i < argc; i++) {
        NbStr *s;
        if (args->items[i].tag != NB_TAG_STR) return nb_null();
        s = (NbStr *)args->items[i].u.p;
        if (s->len > INT64_MAX - cap) nbx_oom();
        cap += s->len;
    }
    {
    NbStr *rs = nbx_str_alloc(cap);
    buf = rs->bytes;
    p = buf;
    for (i = 0; i < n;) {
        unsigned char c = (unsigned char)tpl->bytes[i];
        if (c == 123 || c == 125) {
            if (i + 1 < n && (unsigned char)tpl->bytes[i + 1] == c) {
                *p++ = (char)c;
                i += 2;
            } else if (c == 123 && i + 1 < n
                       && (unsigned char)tpl->bytes[i + 1] == 125
                       && ai < argc) {
                NbStr *s = (NbStr *)args->items[ai].u.p;
                if (s->len > 0) {
                    memcpy(p, s->bytes, (size_t)s->len);
                    p += s->len;
                }
                ai++;
                i += 2;
            } else {
                return nb_null();
            }
        } else {
            int64_t j = i + 1;
            while (j < n && (unsigned char)tpl->bytes[j] != 123
                   && (unsigned char)tpl->bytes[j] != 125) j++;
            if (j > i) {
                memcpy(p, tpl->bytes + i, (size_t)(j - i));
                p += (j - i);
            }
            i = j;
        }
    }
    if (ai != argc) return nb_null();
    rs->len = (int64_t)(p - buf);
    rs->bytes[rs->len] = '\0';
    return nbx_str_wrap(rs);
    }
}

NbVal nb_character(NbVal nv) {
    char *buf;
    int64_t n = nbx_int_arg(nv, "character");

    if (n < 0 || n > 255) nb_panic_msg("character: want int in 0..255");
    {
        NbStr *rs = nbx_str_alloc(1);
        buf = rs->bytes;
        buf[0] = (char)(unsigned char)n;
        return nbx_str_wrap(rs);
    }
}

/* from_bytes：把 arr 里 [from, to) 的字节拷进一个新 str（02 §3 字符串表，
 * v3.35）。语义是 at(str, i) 的逆运算：
 *   * 结果**拷贝**字节，与源数组不共享缓冲区（继续改数组不影响已建好的 str）；
 *   * 元素必须是 0..255 的 int，否则 "byte out of range"；
 *   * 区间半开：0 <= from <= to <= 数组长度，否则 "out of range"；
 *   * 含 NUL 也照常保留（str 的 len 是字节数，不以 NUL 结尾、不截断）。
 * 它存在的理由是 02 §3.3.1 的成本模型：先写到可复用的模块级数组、再一次
 * 成串，于是 to_string / format 的分配次数是 O(1) 而不是 O(输出长度)。 */
NbVal nb_from_bytes(NbVal arr, NbVal fromv, NbVal tov) {
    NbArr *a;
    int64_t from;
    int64_t to;
    int64_t i;
    char *buf;

    if (arr.tag != NB_TAG_ARR) nbx_want_tag(arr, "arr", "from_bytes");
    from = nbx_int_arg(fromv, "from_bytes");
    to = nbx_int_arg(tov, "from_bytes");
    a = (NbArr *)arr.u.p;
    if (from < 0 || to < from || to > a->len)
        nb_panic_msg("from_bytes: out of range");
    {
        NbStr *rs = nbx_str_alloc(to - from);
        buf = rs->bytes;
        for (i = from; i < to; i++) {
            NbVal b = a->items[i];
            if (b.tag != NB_TAG_INT || b.u.i < 0 || b.u.i > 255)
                nb_panic_msg("from_bytes: byte out of range");
            buf[i - from] = (char)(unsigned char)b.u.i;
        }
        return nbx_str_wrap(rs);
    }
}

/* parse_float：首尾 trim ASCII 空白后交给 strtod，必须整串消费；
 * 格式不符 panic。临时副本可以 malloc（不是 panic 路径）。 */
static int nbx_parse_float_val(NbStr *str, double *out) {
    const char *s = str->bytes;
    int64_t len = str->len;
    int64_t begin = 0;
    int64_t end;
    int64_t i;
    char *buf;
    char *stop = NULL;
    double value;

    end = len;
    while (begin < end && nbx_is_space(s[begin])) begin++;
    while (end > begin && nbx_is_space(s[end - 1])) end--;
    if (begin >= end) return 0;

    buf = (char *)malloc((size_t)(end - begin) + 1);
    if (buf == NULL) nbx_oom();
    for (i = begin; i < end; i++) buf[i - begin] = s[i];
    buf[end - begin] = '\0';
    value = strtod(buf, &stop);
    if (stop == buf || stop != buf + (end - begin)) {
        free(buf);
        return 0;
    }
    free(buf);
    *out = value;
    return 1;
}

NbVal nb_parse_float(NbVal sv) {
    NbStr *str = nbx_str_arg(sv, "parse_float");
    double value;
    if (nbx_parse_float_val(str, &value) == 0)
        nb_panic_msg("parse_float: invalid float");
    return nb_float(value);
}

static const char *const nbx_po_names[] = {"has", "value"};
static const int64_t nbx_po_klens[] = {3, 5};
static const NbShape nbx_po_shape = {2, nbx_po_names, nbx_po_klens, 0};

static NbVal nbx_opt_result(int has, NbVal val) {
    NbVal r = nb_rec_new_shape(&nbx_po_shape);
    nb_rec_put(r, 0, nb_int(has));
    if (has) nb_rec_put(r, 1, val);
    return r;
}

/* parse_float_opt：同 parse_float 但不 panic，非法给 none()。 */
NbVal nb_parse_float_opt(NbVal sv) {
    NbStr *str = nbx_str_arg(sv, "parse_float_opt");
    double value;
    if (nbx_parse_float_val(str, &value) == 0) return nbx_opt_result(0, nb_null());
    return nbx_opt_result(1, nb_float(value));
}

static int nbx_is_int_space(unsigned char c) {
    return c == 32 || c == 9 || c == 10 || c == 13;
}

/* parse_int_opt：与 std/core/string.parse_int 同规则（trim 四类空白、可选 '-'、
 * 负数域处理 INT64_MIN、溢出/非法给 none）。 */
NbVal nb_parse_int_opt(NbVal sv) {
    NbStr *str = nbx_str_arg(sv, "parse_int_opt");
    const unsigned char *s = (const unsigned char *)str->bytes;
    int64_t n = str->len;
    int64_t i = 0;
    int64_t end = n;
    int negative = 0;
    uint64_t mag = 0;

    while (i < end && nbx_is_int_space(s[i])) i++;
    while (end > i && nbx_is_int_space(s[end - 1])) end--;
    if (i >= end) return nbx_opt_result(0, nb_null());
    if (s[i] == '-') { negative = 1; i++; }
    if (i >= end) return nbx_opt_result(0, nb_null());
    while (i < end) {
        unsigned char c = s[i];
        unsigned int d;
        if (c < 48 || c > 57) return nbx_opt_result(0, nb_null());
        d = (unsigned int)(c - 48);
        if (mag > 922337203685477580ULL) return nbx_opt_result(0, nb_null());
        if (mag == 922337203685477580ULL && d > (negative ? 8u : 7u))
            return nbx_opt_result(0, nb_null());
        mag = mag * 10u + (uint64_t)d;
        i++;
    }
    if (negative) {
        if (mag == 9223372036854775808ULL)
            return nbx_opt_result(1, nb_int(INT64_MIN));
        return nbx_opt_result(1, nb_int(-(int64_t)mag));
    }
    return nbx_opt_result(1, nb_int((int64_t)mag));
}

/* to_string_float：snprintf "%.17g"。 */
NbVal nb_to_string_float(NbVal fv) {
    char buf[64];
    double f = nbx_float_arg(fv, "to_string_float");
    int n = snprintf(buf, sizeof buf, "%.17g", f);

    if (n < 0 || (size_t)n >= sizeof buf)
        nb_panic_msg("to_string_float: format failed");
    return nbx_str_copy(buf, (int64_t)n);
}

/* int -> 十进制 str；按位从尾部构造，避免负号/INT64_MIN 绝对值回绕。 */
NbVal nb_int_to_string(NbVal xv) {
    int64_t x = nbx_int_arg(xv, "int_to_string");
    uint64_t u = x < 0 ? (uint64_t)0 - (uint64_t)x : (uint64_t)x;
    char buf[32];
    char out[32];
    int n = 0;
    int i;
    int neg = x < 0;

    do {
        buf[n++] = (char)('0' + (int)(u % 10));
        u /= 10;
    } while (u != 0);
    if (neg) buf[n++] = '-';
    for (i = 0; i < n; i++) out[i] = buf[n - 1 - i];
    return nbx_str_copy(out, n);
}

static NbStr nbx_null_str = {(char *)"null", 4};

/* 标量值转 str：int 用十进制，float 用 %.17g，str 原样，null 给 "null"。 */
NbVal nb_value_to_string(NbVal v) {
    if (v.tag == NB_TAG_STR) return v;
    if (v.tag == NB_TAG_INT) return nb_int_to_string(v);
    if (v.tag == NB_TAG_FLOAT) return nb_to_string_float(v);
    if (v.tag == NB_TAG_NULL) return nb_str_ref(&nbx_null_str);
    nb_panic_msg("to_string: cannot convert value");
    return nb_null();
}

static int64_t nbx_int_dec_len(int64_t x) {
    uint64_t u = x < 0 ? (uint64_t)0 - (uint64_t)x : (uint64_t)x;
    int64_t n = 1;
    while (u >= 10) { u /= 10; n++; }
    return n + (x < 0 ? 1 : 0);
}

static char *nbx_int_write(char *p, int64_t x) {
    uint64_t u = x < 0 ? (uint64_t)0 - (uint64_t)x : (uint64_t)x;
    char tmp[24];
    int n = 0;
    int i;
    do {
        tmp[n++] = (char)('0' + (int)(u % 10));
        u /= 10;
    } while (u != 0);
    if (x < 0) *p++ = '-';
    for (i = n - 1; i >= 0; i--) *p++ = tmp[i];
    return p;
}

/* format(tpl, args)：模板扫描、标量参数转字符串与拼接一次完成。 */
NbVal nb_format_values(NbVal tplv, NbVal argsv) {
    NbStr *tpl;
    NbArr *args;
    int64_t argc;
    int64_t n;
    int64_t total = 0;
    int64_t i;
    int64_t ai = 0;
    char *out;
    char *p;

    if (tplv.tag != NB_TAG_STR)
        nb_panic_fmt("format: want str template, got %s", nbx_tag_name(tplv.tag));
    if (argsv.tag != NB_TAG_ARR)
        nb_panic_fmt("format: want arr args, got %s", nbx_tag_name(argsv.tag));
    tpl = (NbStr *)tplv.u.p;
    args = (NbArr *)argsv.u.p;
    argc = args->len;
    n = tpl->len;
    if (n == 0) {
        if (argc != 0) nb_panic_msg("format: too many arguments");
        return tplv;
    }
    if (n == 2 && tpl->bytes[0] == '{' && tpl->bytes[1] == '}') {
        if (argc == 0) nb_panic_msg("format: not enough arguments");
        if (argc > 1) nb_panic_msg("format: too many arguments");
        return nb_value_to_string(args->items[0]);
    }
    if (argc == 0 && memchr(tpl->bytes, '{', (size_t)n) == NULL
        && memchr(tpl->bytes, '}', (size_t)n) == NULL) return tplv;
    if (argc == 1) {
        const char *fb = (const char *)memchr(tpl->bytes, '{', (size_t)n);
        const char *rb = (const char *)memchr(tpl->bytes, '}', (size_t)n);
        if (fb != NULL && rb == fb + 1) {
            const char *rest = fb + 2;
            size_t rn = (size_t)(tpl->bytes + n - rest);
            if (memchr(rest, '{', rn) == NULL && memchr(rest, '}', rn) == NULL) {
                NbVal v = args->items[0];
                int64_t pre = (int64_t)(fb - tpl->bytes);
                int64_t suf = n - pre - 2;
                int64_t alen = 0;
                char ftmp[64];
                int64_t tot;
                char *dst;
                char *q;
                if (v.tag == NB_TAG_STR) alen = ((NbStr *)v.u.p)->len;
                else if (v.tag == NB_TAG_NULL) alen = 4;
                else if (v.tag == NB_TAG_INT) alen = nbx_int_dec_len(v.u.i);
                else if (v.tag == NB_TAG_FLOAT) {
                    int k = snprintf(ftmp, sizeof ftmp, "%.17g", v.u.f);
                    alen = k < 0 ? 0 : k;
                } else {
                    nb_panic_msg("to_string: cannot convert value");
                }
                if (alen > INT64_MAX - n) nbx_oom();
                tot = pre + alen + suf;
                {
                    NbStr *rs = nbx_str_alloc(tot);
                    dst = rs->bytes;
                    q = dst;
                    if (pre > 0) { memcpy(q, tpl->bytes, (size_t)pre); q += pre; }
                    if (v.tag == NB_TAG_STR) {
                        NbStr *sv = (NbStr *)v.u.p;
                        if (sv->len > 0) { memcpy(q, sv->bytes, (size_t)sv->len); q += sv->len; }
                    } else if (v.tag == NB_TAG_NULL) {
                        memcpy(q, "null", 4); q += 4;
                    } else if (v.tag == NB_TAG_INT) {
                        q = nbx_int_write(q, v.u.i);
                    } else {
                        if (alen > 0) { memcpy(q, ftmp, (size_t)alen); q += alen; }
                    }
                    if (suf > 0) memcpy(q, tpl->bytes + pre + 2, (size_t)suf);
                    return nbx_str_wrap(rs);
                }
            }
        }
    }
    for (i = 0; i < argc; i++) {
        NbVal v = args->items[i];
        if (v.tag == NB_TAG_STR) total += ((NbStr *)v.u.p)->len;
        else if (v.tag == NB_TAG_NULL) total += 4;
        else if (v.tag == NB_TAG_INT) total += nbx_int_dec_len(v.u.i);
        else if (v.tag == NB_TAG_FLOAT) {
            char tmp[64];
            int k = snprintf(tmp, sizeof tmp, "%.17g", v.u.f);
            if (k < 0) k = 0;
            total += k;
        } else {
            nb_panic_msg("to_string: cannot convert value");
        }
    }
    for (i = 0; i < n;) {
        unsigned char c = (unsigned char)tpl->bytes[i];
        if (c == '{') {
            if (i + 1 < n && (unsigned char)tpl->bytes[i + 1] == '{') {
                total++; i += 2;
            } else if (i + 1 < n && (unsigned char)tpl->bytes[i + 1] == '}') {
                if (ai >= argc) nb_panic_msg("format: not enough arguments");
                ai++; i += 2;
            } else {
                nb_panic_msg("format: unbalanced braces");
            }
        } else if (c == '}') {
            if (i + 1 < n && (unsigned char)tpl->bytes[i + 1] == '}') {
                total++; i += 2;
            } else {
                nb_panic_msg("format: unbalanced braces");
            }
        } else {
            int64_t j = i + 1;
            while (j < n && (unsigned char)tpl->bytes[j] != '{'
                   && (unsigned char)tpl->bytes[j] != '}') j++;
            total += j - i;
            i = j;
        }
    }
    if (ai != argc) nb_panic_msg("format: too many arguments");
    {
    NbStr *rs = nbx_str_alloc(total);
    out = rs->bytes;
    p = out;
    ai = 0;
    for (i = 0; i < n;) {
        unsigned char c = (unsigned char)tpl->bytes[i];
        if (c == '{') {
            if ((unsigned char)tpl->bytes[i + 1] == '{') {
                *p++ = '{'; i += 2;
            } else {
                NbVal v = args->items[ai++];
                if (v.tag == NB_TAG_STR) {
                    NbStr *sv = (NbStr *)v.u.p;
                    if (sv->len > 0) {
                        memcpy(p, sv->bytes, (size_t)sv->len);
                        p += sv->len;
                    }
                } else if (v.tag == NB_TAG_NULL) {
                    memcpy(p, "null", 4); p += 4;
                } else if (v.tag == NB_TAG_INT) {
                    p = nbx_int_write(p, v.u.i);
                } else {
                    int k = snprintf(p, (size_t)(total - (p - out) + 1),
                                     "%.17g", v.u.f);
                    if (k > 0) p += k;
                }
                i += 2;
            }
        } else if (c == '}') {
            *p++ = '}'; i += 2;
        } else {
            int64_t j = i + 1;
            while (j < n && (unsigned char)tpl->bytes[j] != '{'
                   && (unsigned char)tpl->bytes[j] != '}') j++;
            memcpy(p, tpl->bytes + i, (size_t)(j - i));
            p += j - i;
            i = j;
        }
    }
    *p = '\0';
    rs->len = (int64_t)(p - out);
    rs->bytes[rs->len] = '\0';
    return nbx_str_wrap(rs);
    }
}

/* to_float：int -> double，float 原样；其它类型 panic。 */
NbVal nb_to_float(NbVal v) {
    if (v.tag == NB_TAG_FLOAT) return v;
    if (v.tag == NB_TAG_INT) return nb_float((double)v.u.i);
    nb_panic_fmt("to_float: want int or float, got %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* to_int：float 向零截断；NaN / ±inf / 越界 panic；int 原样。 */
NbVal nb_to_int(NbVal v) {
    double x;

    if (v.tag == NB_TAG_INT) return v;
    if (v.tag != NB_TAG_FLOAT)
        nb_panic_fmt("to_int: want int or float, got %s", nbx_tag_name(v.tag));
    x = v.u.f;
    if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0))
        nb_panic_msg("to_int: float out of int range");
    return nb_int((int64_t)x);
}


/* type_of：类型名。 */
static NbStr nbx_ton_int = {(char *)"int", 3};
static NbStr nbx_ton_str = {(char *)"str", 3};
static NbStr nbx_ton_arr = {(char *)"arr", 3};
static NbStr nbx_ton_rec = {(char *)"rec", 3};
static NbStr nbx_ton_function = {(char *)"function", 8};
static NbStr nbx_ton_null = {(char *)"null", 4};
static NbStr nbx_ton_handle = {(char *)"handle", 6};
static NbStr nbx_ton_float = {(char *)"float", 5};
static NbStr nbx_ton_value = {(char *)"value", 5};

NbVal nb_type_of(NbVal v) {
    switch (v.tag) {
    case NB_TAG_INT: return nb_str_ref(&nbx_ton_int);
    case NB_TAG_STR: return nb_str_ref(&nbx_ton_str);
    case NB_TAG_ARR: return nb_str_ref(&nbx_ton_arr);
    case NB_TAG_REC: return nb_str_ref(&nbx_ton_rec);
    case NB_TAG_FUNCTION: return nb_str_ref(&nbx_ton_function);
    case NB_TAG_NULL: return nb_str_ref(&nbx_ton_null);
    case NB_TAG_HANDLE: return nb_str_ref(&nbx_ton_handle);
    case NB_TAG_FLOAT: return nb_str_ref(&nbx_ton_float);
    default: return nb_str_ref(&nbx_ton_value);
    }
}

/* match：类型 + 值，先比 tag 再比内容（01 §4.3）。 */
/* match INT：先比 tag 再比 int。 */
int64_t nb_match_int(NbVal v, int64_t lit) {
    if (v.tag == NB_TAG_INT) return v.u.i == lit ? 1 : 0;
    if (v.tag == NB_TAG_REC) {
        NbRec *r = (NbRec *)v.u.p;
        if (r != NULL && r->shape != NULL && r->shape->n > 0
            && r->vals != NULL && r->shape->names != NULL
            && r->shape->names[0] != NULL && r->shape->klens[0] == 1
            && r->shape->names[0][0] == 'k' && r->vals[0].tag == NB_TAG_INT)
            return r->vals[0].u.i == lit ? 1 : 0;
    }
    return 0;
}

/* match FLOAT：IEEE 相等；-0.0 命中 0.0，NaN 永不命中。 */
int64_t nb_match_float(NbVal v, double lit) {
    return (v.tag == NB_TAG_FLOAT && v.u.f == lit) ? 1 : 0;
}

/* match STR：先比 tag，再比长度与字节。 */
int64_t nb_match_str(NbVal v, const char *bytes, int64_t len) {
    NbStr *s;

    if (v.tag != NB_TAG_STR) return 0;
    s = (NbStr *)v.u.p;
    if (s->len != len) return 0;
    if (len <= 0) return 1;
    if (bytes == NULL || s->bytes == NULL) return 0;
    return memcmp(s->bytes, bytes, (size_t)len) == 0 ? 1 : 0;
}

/* match null。 */
int64_t nb_match_null(NbVal v) {
    return v.tag == NB_TAG_NULL ? 1 : 0;
}
