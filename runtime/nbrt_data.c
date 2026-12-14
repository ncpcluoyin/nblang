/* ==================================================================
 * nbrt_data.c - 作用域/槽位、闭包调用、record/array、迭代
 * ==================================================================
 *
 * 09 §2 的帧模型：块 = NScope，槽位号编译期分配，运行期只有 (depth, idx)。
 * 槽位读写（nb_slot_get / nb_slot_set）已内联进 nbrt.h；这里保留建块
 * （nb_scope_new）、建槽（nb_slot_def）与数据结构的构造/访问。
 * ================================================================== */

#include "nbrt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* -------------------------------------------------------------- *
 * 7. 作用域与槽位
 * -------------------------------------------------------------- */

/* frozen 区的大小：前 n 字节是只读标志，按指针大小向上对齐后再放 n 个
 * 名字指针。槽位一旦初始化，u.p 已经是值而不是名字，所以 "immutable: x"
 * 只能从这张名字表里取名字。表跟 frozen 走同一次分配，不额外 malloc。 */
static size_t nbx_frozen_region_size(int64_t n) {
    size_t bytes;
    size_t pad;

    if ((uint64_t)n > (uint64_t)(SIZE_MAX / (sizeof(NbStr *) + 1))) nbx_oom();
    bytes = (size_t)n;
    pad = (sizeof(NbStr *) - (bytes % sizeof(NbStr *))) % sizeof(NbStr *);
    return bytes + pad + (size_t)n * sizeof(NbStr *);
}

/* 新建作用域：NScope + slots[n] + frozen[n]（及其后的名字表）；
 * 槽位未初始化（tag -1）。 */
NScope *nb_scope_new(NScope *parent, int64_t n) {
    NScope *s;
    NbStr **names;
    int64_t i;

    if (n < 0) nb_panic_fmt("scope: negative slot count: %lld", (long long)n);
    s = (NScope *)nbx_arena_alloc(sizeof(NScope));
    s->parent = parent;
    s->n = n;
    s->slots = (n > 0) ? (NbVal *)nbx_alloc_mul(n, sizeof(NbVal)) : NULL;
    s->frozen = (n > 0) ? (uint8_t *)nbx_arena_alloc(nbx_frozen_region_size(n)) : NULL;
    names = (n > 0) ? nbx_names(s) : NULL;
    for (i = 0; i < n; i++) {
        s->slots[i].tag = NB_TAG_UNINIT;
        s->slots[i].u.p = NULL;
        s->frozen[i] = 0;
        names[i] = NULL;
    }
    return s;
}

/* 建立槽位：tag=-1，名字放 arena 的 NbStr（同时记进名字表），frozen 写入。 */
void nb_slot_def(NScope *s, int64_t idx, const char *name, int64_t frozen) {
    NbVal nameval;

    if (s == NULL) nb_panic_msg("slot_def: null scope");
    nbx_slot_index(s, idx);
    if (name == NULL) nb_panic_msg("slot_def: null name");
    nameval = nb_str(name, (int64_t)strlen(name));
    s->slots[idx].tag = NB_TAG_UNINIT;
    s->slots[idx].u.p = nameval.u.p;
    nbx_names(s)[idx] = (NbStr *)nameval.u.p;
    s->frozen[idx] = frozen != 0 ? 1 : 0;
}


/* -------------------------------------------------------------- *
 * 8. 闭包与调用
 * -------------------------------------------------------------- */

/* 生成的 C 里函数的统一签名。 */
typedef NbVal (*NbxCode)(NScope *env, NbVal *argv, int64_t argc);

/* 建闭包：code + env + arity；arity == -1 表示变长（FFI rest 用）。 */
NbVal nb_closure_new(void *code, NScope *env, int64_t arity) {
    NbClosure *c;
    NbVal v;

    if (code == NULL) nb_panic_msg("function: null code");
    if (arity < -1) nb_panic_fmt("function: bad arity: %lld", (long long)arity);
    c = (NbClosure *)nbx_arena_alloc(sizeof(NbClosure));
    c->code = code;
    c->env = env;
    c->arity = arity;
    v.tag = NB_TAG_FUNCTION;
    v.u.p = c;
    return v;
}

/* 调用：非 function panic "not a function"；固定 arity 检查个数；
 * arity == -1 跳过个数检查（下限由 glue 自己检查）。 */
NbVal nb_call(NbVal f, NbVal *argv, int64_t argc) {
    NbClosure *c;

    if (f.tag != NB_TAG_FUNCTION) nb_panic_msg("not a function");
    c = (NbClosure *)f.u.p;
    if (c == NULL || c->code == NULL) nb_panic_msg("not a function");
    if (argc < 0) nb_panic_msg("arity: negative argument count");
    if (c->arity >= 0 && argc != c->arity) nb_panic_arity(c->arity, argc);
    return ((NbxCode)c->code)(c->env, argv, argc);
}

/* 实参个数检查：不符 panic "arity: want want, got got"。 */
void nb_arity(int64_t got, int64_t want) {
    if (got != want) nb_panic_arity(want, got);
}


/* -------------------------------------------------------------- *
 * 9. 数据
 * -------------------------------------------------------------- */

/* 取 arr 负载；tag 错 panic "<who>: want arr, got X"。 */
static NbArr *nbx_arr(NbVal v, const char *who) {
    if (v.tag != NB_TAG_ARR)
        nb_panic_fmt("%s: want arr, got %s", who, nbx_tag_name(v.tag));
    return (NbArr *)v.u.p;
}

/* 新建记录：字段全为 key=NULL/klen=0/v=null，字段集按构造顺序。 */
NbVal nb_rec_new(int64_t n) {
    NbRec *r;
    NbVal v;
    int64_t i;

    if (n < 0) nb_panic_fmt("record: negative field count: %lld", (long long)n);
    r = (NbRec *)nbx_arena_alloc(sizeof(NbRec));
    r->n = n;
    r->f = (n > 0) ? (NbField *)nbx_alloc_mul(n, sizeof(NbField)) : NULL;
    r->hint = 0;
    for (i = 0; i < n; i++) {
        r->f[i].key = NULL;
        r->f[i].klen = 0;
        r->f[i].v = nb_null();
    }
    v.tag = NB_TAG_REC;
    v.u.p = r;
    return v;
}

/* 写字段名（拷贝进 arena）并清空该字段值。 */
void nb_rec_key(NbVal rec, int64_t idx, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "rec_key");
    char *copy;
    int64_t i;

    if (idx < 0 || idx >= r->n)
        nb_panic_fmt("rec_key: index out of range: %lld", (long long)idx);
    if (klen < 0) nb_panic_fmt("rec_key: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("rec_key: null key");
    copy = (char *)nbx_alloc_mul(klen > 0 ? klen : 1, 1);
    for (i = 0; i < klen; i++) copy[i] = key[i];
    r->f[idx].key = copy;
    r->f[idx].klen = klen;
    r->f[idx].v = nb_null();
}

/* 写字段值；idx 由 codegen 保证在范围内。 */
void nb_rec_put(NbVal rec, int64_t idx, NbVal v) {
    NbRec *r = nbx_rec(rec, "rec_put");

    if (idx < 0 || idx >= r->n)
        nb_panic_fmt("rec_put: index out of range: %lld", (long long)idx);
    r->f[idx].v = v;
}

/* 新建数组：元素全 null。 */
NbVal nb_arr_new(int64_t n) {
    NbArr *a;
    NbVal v;
    int64_t i;

    if (n < 0) nb_panic_fmt("array: negative size: %lld", (long long)n);
    a = (NbArr *)nbx_arena_alloc(sizeof(NbArr));
    a->len = n;
    a->items = (n > 0) ? (NbVal *)nbx_alloc_mul(n, sizeof(NbVal)) : NULL;
    for (i = 0; i < n; i++) a->items[i] = nb_null();
    v.tag = NB_TAG_ARR;
    v.u.p = a;
    return v;
}

/* 写数组元素；idx 由 codegen 保证在范围内。 */
void nb_arr_put(NbVal arr, int64_t idx, NbVal v) {
    NbArr *a = nbx_arr(arr, "arr_put");

    if (idx < 0 || idx >= a->len)
        nb_panic_fmt("arr_put: index out of range: %lld", (long long)idx);
    a->items[idx] = v;
}

/* grow(a, n)：长度 n 的新数组，前 a->len 个元素照抄、其余 null；语义是纯函数。
 * n < a->len panic；非 arr panic；n 非 int 由 glue 的 nb_arg_int 拦下
 * （02 §3 数据表把 grow 写成 `value int → value`）。
 * 02 允许实现把元素区在 arena 顶端时原地延长，这里先退回复制——最坏等于旧版。 */
NbVal nb_arr_grow(NbVal arr, NbVal n) {
    NbArr *src = nbx_arr(arr, "grow");
    NbVal out;
    NbArr *dst;
    int64_t new_len = nbx_int_arg(n, "grow");
    int64_t i;

    if (new_len < src->len)
        nb_panic_fmt("grow: cannot shrink %lld to %lld",
                     (long long)src->len, (long long)new_len);
    out = nb_arr_new(new_len);
    dst = (NbArr *)out.u.p;
    for (i = 0; i < src->len; i++) dst->items[i] = src->items[i];
    return out;
}

/* n 个 v 的新数组；n < 0 panic。 */
NbVal nb_filled(NbVal n, NbVal v) {
    NbVal arr;
    NbArr *a;
    int64_t len = nbx_int_arg(n, "filled");
    int64_t i;

    if (len < 0) nb_panic_fmt("filled: negative size: %lld", (long long)len);
    arr = nb_arr_new(len);
    a = (NbArr *)arr.u.p;
    for (i = 0; i < len; i++) a->items[i] = v;
    return arr;
}

/* has_field：0/1。 */
NbVal nb_has_field(NbVal rec, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "has_field");

    if (klen < 0) nb_panic_fmt("has_field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("has_field: null key");
    return nb_int(nbx_field_index(r, key, klen) >= 0 ? 1 : 0);
}

/* keys：字段名数组，保持插入序。 */
NbVal nb_keys(NbVal rec) {
    NbRec *r = nbx_rec(rec, "keys");
    NbVal out = nb_arr_new(r->n);
    int64_t i;

    for (i = 0; i < r->n; i++)
        nb_arr_put(out, i, nb_str(r->f[i].key, r->f[i].klen));
    return out;
}

/* len：str 字节数 / arr 元素数 / rec 字段数；其它类型 panic。 */
NbVal nb_len(NbVal v) {
    switch (v.tag) {
    case NB_TAG_STR: return nb_int(((NbStr *)v.u.p)->len);
    case NB_TAG_ARR: return nb_int(((NbArr *)v.u.p)->len);
    case NB_TAG_REC: return nb_int(((NbRec *)v.u.p)->n);
    default:
        nb_panic_fmt("len: want str, arr or rec, got %s", nbx_tag_name(v.tag));
        return nb_null();
    }
}

/* slice：半开区间 [from, to)；str 借原字节，arr 拷元素。
 * 负数 / from > to / 越界 panic。 */
NbVal nb_slice(NbVal v, NbVal from, NbVal to) {
    int64_t a;
    int64_t b;

    if (from.tag != NB_TAG_INT)
        nb_panic_fmt("slice: want int, got %s", nbx_tag_name(from.tag));
    if (to.tag != NB_TAG_INT)
        nb_panic_fmt("slice: want int, got %s", nbx_tag_name(to.tag));
    a = from.u.i;
    b = to.u.i;

    if (v.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)v.u.p;
        if (a < 0 || b < a || b > s->len) nb_panic_msg("slice: out of range");
        if (b == a) return nb_str(NULL, 0);
        return nb_str(s->bytes != NULL ? s->bytes + a : NULL, b - a);
    }
    if (v.tag == NB_TAG_ARR) {
        NbArr *src = (NbArr *)v.u.p;
        NbVal out;
        NbArr *dst;
        int64_t i;

        if (a < 0 || b < a || b > src->len) nb_panic_msg("slice: out of range");
        out = nb_arr_new(b - a);
        dst = (NbArr *)out.u.p;
        for (i = 0; i < b - a; i++) dst->items[i] = src->items[a + i];
        return out;
    }
    nb_panic_fmt("slice: want str or arr, got %s", nbx_tag_name(v.tag));
    return nb_null();
}


/* -------------------------------------------------------------- *
 * 10. 迭代与 match
 * -------------------------------------------------------------- */

/* for 的迭代长度：arr/str，返回 int 值（09 §5.8 存进 NbVal 临时变量）。
 * 其它类型 panic。 */
NbVal nb_iter_len(NbVal v) {
    if (v.tag == NB_TAG_ARR) return nb_int(((NbArr *)v.u.p)->len);
    if (v.tag == NB_TAG_STR) return nb_int(((NbStr *)v.u.p)->len);
    nb_panic_fmt("for: cannot iterate %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* for 的迭代取值：arr 给元素、str 给 int 字节；越界 panic。 */
NbVal nb_iter_at(NbVal v, NbVal idx) {
    int64_t i;

    if (idx.tag != NB_TAG_INT)
        nb_panic_fmt("for: want int index, got %s", nbx_tag_name(idx.tag));
    i = idx.u.i;
    if (v.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)v.u.p;
        if (i < 0 || i >= a->len) nb_panic_msg("index out of range");
        return a->items[i];
    }
    if (v.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)v.u.p;
        if (i < 0 || i >= s->len) nb_panic_msg("index out of range");
        return nb_int((int64_t)(unsigned char)s->bytes[i]);
    }
    nb_panic_fmt("for: cannot iterate %s", nbx_tag_name(v.tag));
    return nb_null();
}
