/* ==================================================================
 * nbrt_ffi.c - FFI glue 辅助（07 §2–§5）
 * ==================================================================
 *
 * 这些函数只由编译器生成的 glue 调用（07 §8），不出现在任何 .mud 里。
 * 角色转换的契约：int ↔ int64_t（不用 long）、str 含 \0 会 panic、handle
 * 关闭后 panic、out_bytes 的缓冲来自 arena。
 * ================================================================== */

#include "nbrt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* -------------------------------------------------------------- *
 * 13. FFI glue 辅助（07 §2–§5）
 * -------------------------------------------------------------- */

/* 角色 int / float / handle 的热路径在 nbrt.h 里内联（v3.41）：每个 std
 * 原语调用都要做一次角色转换，跨目标文件调用一次就要 2~3 ns。
 * 下面只剩冷路径（错误分支）和无法内联的 str 副本。 */

/* 角色 str：tag 错 panic；含 \0 panic "embedded nul"；
 * 在 arena 造 NUL 终止副本并把长度写回 *len。 */
char *nbx_arg_str_slow(NbVal v, const char *who, size_t *len) {
    NbStr *s;
    char *buf;
    int64_t i;

    if (v.tag != NB_TAG_STR) nbx_want_tag(v, "str", who);
    if (len == NULL) nb_panic_msg("arg_str: null length pointer");
    s = (NbStr *)v.u.p;
    for (i = 0; i < s->len; i++) {
        if (s->bytes[i] == '\0') nb_panic_msg("embedded nul");
    }
    buf = nbx_cstr_copy(s->bytes, s->len, "arg_str");
    *len = (size_t)s->len;
    return buf;
}

/* 角色 handle 的冷路径：语言 null 直接给 NULL（07 §2），tag 错 panic，
 * 已关闭 panic "closed handle"。 */
NbHandle *nbx_arg_handle_slow(NbVal v, const char *who) {
    NbHandle *h;

    if (v.tag == NB_TAG_NULL) return NULL;
    if (v.tag != NB_TAG_HANDLE) nbx_want_tag(v, "handle", who);
    h = (NbHandle *)v.u.p;
    if (h == NULL || h->p == NULL) nb_panic_msg("closed handle");
    return h;
}

/* 裸指针 -> handle，不检查 NULL（c_bind_alloc 用；07 §8.1）。 */
NbVal nb_handle_from(void *p) {
    NbHandle *h;
    NbVal v;

    h = (NbHandle *)nbx_arena_alloc_kind(NBX_GC_HANDLE, sizeof(NbHandle));
    h->p = p;
    v.tag = NB_TAG_HANDLE;
    v.u.p = h;
    return v;
}

/* arena 分配 n 字节并清零（c_bind_alloc 的 sizeof(T) 走这里；07 §8.1）。 */
void *nb_arena_zero(int64_t n) {
    void *mem;

    if (n < 0) nb_panic_fmt("arena: negative size: %lld", (long long)n);
    mem = nbx_alloc_mul(n > 0 ? n : 1, 1);
    memset(mem, 0, (size_t)(n > 0 ? n : 1));
    return mem;
}

/* NULL -> null，否则造 handle。 */
NbVal nb_handle_or_null(void *p) {
    NbHandle *h;
    NbVal v;

    if (p == NULL) return nb_null();
    h = (NbHandle *)nbx_arena_alloc_kind(NBX_GC_HANDLE, sizeof(NbHandle));
    h->p = p;
    v.tag = NB_TAG_HANDLE;
    v.u.p = h;
    return v;
}

/* handle! 返回角色：NULL 视为失败 panic "null handle"。 */
NbVal nb_handle_require(void *p, const char *who) {
    (void)who;
    if (p == NULL) nb_panic_msg("null handle");
    return nb_handle_or_null(p);
}

/* 标量构造器：int。 */
NbVal nb_scalar_int(int64_t v) {
    return nb_int(v);
}

/* 标量构造器：float。 */
NbVal nb_scalar_float(double v) {
    return nb_float(v);
}

/* 标量构造器：str（07 §3）；C 的 NULL 是错误，panic "null str"。 */
NbVal nb_scalar_str(const char *s) {
    if (s == NULL) nb_panic_msg("null str");
    return nbx_str_copy(s, (int64_t)strlen(s));
}

char *nb_str_to_cstr(NbVal v) {
    size_t len = 0;
    const char *p;
    char *buf;
    if (v.tag != NB_TAG_STR) nbx_want_tag(v, "str", "nb_str_to_cstr");
    p = nb_arg_str(v, "nb_str_to_cstr", &len);
    buf = (char *)malloc(len + 1);
    if (buf == NULL) nbx_oom();
    if (len > 0) memcpy(buf, p, len);
    buf[len] = '\0';
    return buf;
}

/* out_bytes 缓冲：cap 字节，cap < 0 panic，至少 1 字节。 */
char *nb_bytes_alloc(int64_t cap) {
    if (cap < 0)
        nb_panic_fmt("bytes: negative capacity: %lld", (long long)cap);
    return (char *)nbx_alloc_mul(cap > 0 ? cap : 1, 1);
}

/* 借用 arena 缓冲造 str（out_bytes/bytes 返回角色用）。 */
NbVal nb_str_take(char *bytes, int64_t len) {
    if (len < 0) nb_panic_fmt("str: negative length: %lld", (long long)len);
    if (len > 0 && bytes == NULL) nb_panic_msg("str: null data");
    return nb_str(bytes, len);
}
