/* ==================================================================
 * nbrt_data.c - 作用域/槽位、闭包调用、record/array、迭代
 * ==================================================================
 *
 * 09 §2 的帧模型：块 = NScope，槽位号编译期分配，运行期只有 (depth, idx)。
 * 槽位读写（nb_slot_get / nb_slot_set）已内联进 nbrt.h；这里只保留
 * 堆作用域的建立（nb_scope_new）与数据结构的构造/访问。名字/冻结位是
 * 编译期静态表，运行期不分配。
 * ================================================================== */

#include "nbrt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* -------------------------------------------------------------- *
 * 7. 作用域与槽位
 * -------------------------------------------------------------- */

/* 新建堆作用域：NScope + slots；名字/冻结位来自编译期静态表（09 §2 v3.36）。
 *
 * 运行期不再为每个槽分配名字（旧的 nb_slot_def 已删）：槽位数 × 块执行
 * 次数 是编译器自身的头号开销（一次自举 2900 万次）。 */
NScope *nb_scope_new(NScope *parent, int64_t n, const char *const *names,
                     const uint8_t *frozen) {
    NScope *s;

    if (n < 0) nb_panic_fmt("scope: negative slot count: %lld", (long long)n);
    if (n > 0 && names == NULL) nb_panic_msg("scope: null names");
    if (n > 0 && frozen == NULL) nb_panic_msg("scope: null frozen");
    s = (NScope *)nbx_arena_alloc_kind(NBX_GC_SCOPE, sizeof(NScope));
    s->parent = parent;
    s->n = n;
    s->names = names;
    s->frozen = frozen;
    s->slots = NULL;
    if (n > 0) s->slots = (NbVal *)nbx_alloc_mul(n, sizeof(NbVal));
    if (n > 0) nbx_slots_uninit(s->slots, n);
    return s;
}


/* -------------------------------------------------------------- *
 * 8. 闭包与调用
 * -------------------------------------------------------------- */

/* 建闭包：code + env + arity；arity == -1 表示变长（FFI rest 用）。 */
NbVal nb_closure_new(void *code, NScope *env, int64_t arity) {
    NbClosure *c;
    NbVal v;

    if (code == NULL) nb_panic_msg("function: null code");
    if (arity < -1) nb_panic_fmt("function: bad arity: %lld", (long long)arity);
    c = (NbClosure *)nbx_arena_alloc_kind(NBX_GC_CLOSURE, sizeof(NbClosure));
    c->code = code;
    c->env = env;
    c->arity = arity;
    v.tag = NB_TAG_FUNCTION;
    v.u.p = c;
    return v;
}

/* nb_call 已内联到 nbrt.h（v3.36）：它是每条动态调用必经之路，跨编译单元
 * 的普通函数调用让 C 编译器永远没法把它摊平进调用点。 */


/* -------------------------------------------------------------- *
 * 9. 数据
 * -------------------------------------------------------------- */

/* 取 arr 负载；tag 错 panic "<who>: want arr, got X"。 */
static NbArr *nbx_arr(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_ARR))
        nb_panic_fmt("%s: want arr, got %s", who, nbx_tag_name(v.tag));
    return (NbArr *)v.u.p;
}

static void nbx_fill_vals(NbVal *dst, int64_t n, NbVal v);

/* 新建记录（v3.43 静态形状）：字段名/长度来自编译期静态表，对象只留值。
 * 字段值先填 null，与旧语义一致（构造后未填的字段读到 null）。 */
NbVal nb_rec_new_shape(const NbShape *shape) {
    NbRec *r;
    NbVal v;

    if (shape == NULL) nb_panic_msg("record: null shape");
    if (shape->n < 0)
        nb_panic_fmt("record: negative field count: %lld", (long long)shape->n);
    if (shape->n > (int64_t)((SIZE_MAX - sizeof(NbRec)) / sizeof(NbVal))) nbx_oom();
    r = (NbRec *)nbx_arena_alloc_kind(NBX_GC_REC,
            sizeof(NbRec) + (size_t)shape->n * sizeof(NbVal));
    r->shape = shape;
    r->vals = shape->n > 0 ? (NbVal *)(r + 1) : NULL;
    nbx_fill_vals(r->vals, shape->n, nb_null());
    v.tag = NB_TAG_REC;
    v.u.p = r;
    return v;
}

NbVal nb_rec_new_shape_u(const NbShape *shape) {
    NbRec *r;
    NbVal v;

    if (shape == NULL) nb_panic_msg("record: null shape");
    if (shape->n < 0)
        nb_panic_fmt("record: negative field count: %lld", (long long)shape->n);
    if (shape->n > (int64_t)((SIZE_MAX - sizeof(NbRec)) / sizeof(NbVal))) nbx_oom();
    r = (NbRec *)nbx_arena_alloc_kind(NBX_GC_REC,
            sizeof(NbRec) + (size_t)shape->n * sizeof(NbVal));
    r->shape = shape;
    r->vals = shape->n > 0 ? (NbVal *)(r + 1) : NULL;
    v.tag = NB_TAG_REC;
    v.u.p = r;
    return v;
}

/* 旧接口（兼容 stage0 与旧编译器生成的 C）：n 个字段、名字由 nb_rec_key 填。
 * 建一个运行期 shape（名字/长度数组在 arena），对象布局与静态形状一致。 */
NbVal nb_rec_new(int64_t n) {
    NbShape *sh;
    NbRec *r;
    NbVal v;
    int64_t i;

    if (n < 0) nb_panic_fmt("record: negative field count: %lld", (long long)n);
    r = (NbRec *)nbx_arena_alloc_kind(NBX_GC_REC, sizeof(NbRec));
    r->shape = NULL;
    r->vals = NULL;
    sh = (NbShape *)nbx_arena_alloc_kind(NBX_GC_SHAPE, sizeof(NbShape));
    sh->n = n;
    sh->names = NULL;
    sh->klens = NULL;
    sh->frozen = 0;
    r->shape = sh;
    if (n > 0) {
        sh->names = (const char *const *)nbx_alloc_mul(n, sizeof(char *));
        sh->klens = (const int64_t *)nbx_alloc_mul(n, sizeof(int64_t));
        r->vals = (NbVal *)nbx_alloc_mul(n, sizeof(NbVal));
        memset((void *)sh->names, 0, (size_t)n * sizeof(char *));
        memset((void *)sh->klens, 0, (size_t)n * sizeof(int64_t));
        nbx_fill_vals(r->vals, n, nb_null());
    }
    v.tag = NB_TAG_REC;
    v.u.p = r;
    return v;
}

/* 旧接口：写字段名（拷贝进 arena）并清空该字段值。只用于 nb_rec_new 建的
 * 动态形状记录。 */
void nb_rec_key(NbVal rec, int64_t idx, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "rec_key");
    NbShape *sh = (NbShape *)r->shape;
    char *copy;

    if (idx < 0 || idx >= sh->n)
        nb_panic_fmt("rec_key: index out of range: %lld", (long long)idx);
    if (klen < 0) nb_panic_fmt("rec_key: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("rec_key: null key");
    copy = (char *)nbx_alloc_mul(klen > 0 ? klen : 1, 1);
    if (klen > 0) memcpy(copy, key, (size_t)klen);
    ((const char **)sh->names)[idx] = copy;
    ((int64_t *)sh->klens)[idx] = klen;
    r->vals[idx] = nb_null();
}

/* 写字段值；idx 由 codegen 保证在范围内。 */
void nb_rec_put(NbVal rec, int64_t idx, NbVal v) {
    NbRec *r = nbx_rec(rec, "rec_put");

    if (r->shape == NULL || idx < 0 || idx >= r->shape->n)
        nb_panic_fmt("rec_put: index out of range: %lld", (long long)idx);
    r->vals[idx] = v;
    nbx_gc_wb(r, v);
}

/* 只分配、不填元素：内部用（新建后一定会覆盖全部元素的那种）。
 * v3.42：nb_filled / grow 原本先 nb_arr_new 填一遍 null 再覆盖，
 * 等于每个元素白写一次（一次自举几千万个元素）。 */
NBX_LEAF NbArr *nbx_arr_alloc(int64_t n) {
    NbArr *a;

    if (n < 0) nb_panic_fmt("array: negative size: %lld", (long long)n);
    if (n > (int64_t)((SIZE_MAX - sizeof(NbArr)) / sizeof(NbVal))) nbx_oom();
    a = (NbArr *)nbx_arena_alloc_kind(NBX_GC_ARR,
            sizeof(NbArr) + (size_t)n * sizeof(NbVal));
    a->len = n;
    a->items = n > 0 ? (NbVal *)(a + 1) : NULL;
    return a;
}

static void nbx_fill_vals(NbVal *dst, int64_t n, NbVal v) {
    int64_t i;
    for (i = 0; i < n; i++) dst[i] = v;
}

static NbVal nbx_arr_wrap(NbArr *a) {
    NbVal v;

    v.tag = NB_TAG_ARR;
    v.u.p = a;
    return v;
}

/* 空数组共享的静态对象（不可写元素，长度 0）。 */
static NbArr nbx_empty_arr = {0, NULL};

/* 新建数组：元素全 null。 */
NbVal nb_arr_new(int64_t n) {
    NbArr *a;
    if (n == 0) return nbx_arr_wrap(&nbx_empty_arr);
    a = nbx_arr_alloc(n);
    nbx_fill_vals(a->items, n, nb_null());
    return nbx_arr_wrap(a);
}

NbVal nb_arr_new_u(int64_t n) {
    if (n == 0) return nbx_arr_wrap(&nbx_empty_arr);
    return nbx_arr_wrap(nbx_arr_alloc(n));
}

NbVal nb_is_str(NbVal v) {
    return nb_int(v.tag == NB_TAG_STR ? 1 : 0);
}

NbVal nb_is_int(NbVal v) {
    return nb_int(v.tag == NB_TAG_INT ? 1 : 0);
}

NbVal nb_is_float(NbVal v) {
    return nb_int(v.tag == NB_TAG_FLOAT ? 1 : 0);
}

NbVal nb_is_arr(NbVal v) {
    return nb_int(v.tag == NB_TAG_ARR ? 1 : 0);
}

NbVal nb_is_rec(NbVal v) {
    return nb_int(v.tag == NB_TAG_REC ? 1 : 0);
}

NbVal nb_is_null(NbVal v) {
    return nb_int(v.tag == NB_TAG_NULL ? 1 : 0);
}

NbVal nb_is_function(NbVal v) {
    return nb_int(v.tag == NB_TAG_FUNCTION ? 1 : 0);
}

NbVal nb_is_num(NbVal v) {
    return nb_int(nbx_is_num(v) ? 1 : 0);
}

NbVal nb_is_handle(NbVal v) {
    return nb_int(v.tag == NB_TAG_HANDLE ? 1 : 0);
}

/* 写数组元素；idx 由 codegen 保证在范围内。 */
void nb_arr_put(NbVal arr, int64_t idx, NbVal v) {
    NbArr *a = nbx_arr(arr, "arr_put");

    if (idx < 0 || idx >= a->len)
        nb_panic_fmt("arr_put: index out of range: %lld", (long long)idx);
    a->items[idx] = v;
    nbx_gc_wb(a, v);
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

    if (new_len < src->len)
        nb_panic_fmt("grow: cannot shrink %lld to %lld",
                     (long long)src->len, (long long)new_len);
    dst = nbx_arr_alloc(new_len);
    if (src->len > 0)
        memcpy(dst->items, src->items, (size_t)src->len * sizeof(NbVal));
    if (new_len > src->len)
        nbx_fill_vals(dst->items + src->len, new_len - src->len, nb_null());
    return nbx_arr_wrap(dst);
}

NbVal nb_vec_to_arr(NbVal blocksv, NbVal sizev) {
    NbArr *blocks = nbx_arr(blocksv, "to_array");
    int64_t n = nbx_int_arg(sizev, "to_array");
    NbArr *dst;
    int64_t idx = 0;
    int64_t bi = 0;

    if (n < 0) nb_panic_fmt("array: negative size: %lld", (long long)n);
    if (n == 0) return nbx_arr_wrap(&nbx_empty_arr);
    dst = nbx_arr_alloc(n);
    while (idx < n) {
        NbVal blkv;
        NbArr *blk;
        int64_t take;
        if (bi >= blocks->len) nb_panic_msg("index out of range");
        blkv = blocks->items[bi];
        if (blkv.tag != NB_TAG_ARR)
            nb_panic_fmt("to_array: want arr, got %s", nbx_tag_name(blkv.tag));
        blk = (NbArr *)blkv.u.p;
        take = blk->len;
        if (take > 32) take = 32;
        if (take > n - idx) take = n - idx;
        if (take <= 0) nb_panic_msg("index out of range");
        memcpy(dst->items + idx, blk->items, (size_t)take * sizeof(NbVal));
        idx += take;
        bi++;
    }
    return nbx_arr_wrap(dst);
}

/* n 个 v 的新数组；n < 0 panic。 */
NbVal nb_filled(NbVal n, NbVal v) {
    NbVal arr;
    NbArr *a;
    int64_t len = nbx_int_arg(n, "filled");

    if (len < 0) nb_panic_fmt("filled: negative size: %lld", (long long)len);
    if (len == 0) return nbx_arr_wrap(&nbx_empty_arr);
    a = nbx_arr_alloc(len);
    nbx_fill_vals(a->items, len, v);
    arr = nbx_arr_wrap(a);
    return arr;
}

static const char *const nbx_opt_names[] = {"has", "value"};
static const int64_t nbx_opt_klens[] = {3, 5};
static const NbShape nbx_opt_shape = {2, nbx_opt_names, nbx_opt_klens, 0};

static NbVal nbx_opt_val(int has, NbVal val) {
    NbVal r = nb_rec_new_shape(&nbx_opt_shape);
    nb_rec_put(r, 0, nb_int(has));
    if (has) nb_rec_put(r, 1, val);
    return r;
}

NbVal nb_at_opt(NbVal av, NbVal iv) {
    int64_t idx = nbx_int_arg(iv, "at_opt");
    int64_t len = 0;
    NbVal val = nb_null();
    NbVal r;
    int has = 0;
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        len = a->len;
        if (idx >= 0 && idx < len) { has = 1; val = a->items[idx]; }
    } else if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        len = s->len;
        if (idx >= 0 && idx < len) {
            has = 1;
            val = nb_int((unsigned char)s->bytes[idx]);
        }
    } else {
        nb_panic_fmt("at_opt: want str or arr, got %s", nbx_tag_name(av.tag));
    }
    r = nb_rec_new_shape(&nbx_opt_shape);
    nb_rec_put(r, 0, nb_int(has));
    nb_rec_put(r, 1, val);
    return r;
}

/* has_field：0/1。 */
/* keys：字段名数组，保持插入序（名字来自 shape 静态表）。 */
/* keys 缓存（v3.49）：同一 shape 的字段名 NbStr 只建一次（str 不可变），
 * 每次返回新数组但只拷贝指针。若以后实现 GC，这里需要登记为根。 */
#define NBX_KEYCACHE_SIZE 64
typedef struct {
    const NbShape *shape;
    NbVal master;
} NbxKeyCache;
static NbxKeyCache nbx_keycache[NBX_KEYCACHE_SIZE];

NbVal nb_keys(NbVal rec) {
    NbRec *r = nbx_rec(rec, "keys");
    const NbShape *sh = r->shape;
    NbxKeyCache *slot;
    NbVal out;
    int64_t i;

    if (sh == NULL) nb_panic_msg("keys: record has no shape");
    slot = &nbx_keycache[((uintptr_t)sh >> 4) & (NBX_KEYCACHE_SIZE - 1)];
    if (slot->shape != sh) {
        NbVal master = nb_arr_new(sh->n);
        for (i = 0; i < sh->n; i++)
            nb_arr_put(master, i, nb_str(sh->names[i], sh->klens[i]));
        slot->shape = sh;
        slot->master = master;
        nb_gc_add_root(&slot->master);
    };
    out = nb_arr_new(sh->n);
    if (sh->n > 0) {
        NbArr *dst = (NbArr *)out.u.p;
        NbArr *src = (NbArr *)slot->master.u.p;
        memcpy(dst->items, src->items, (size_t)sh->n * sizeof(NbVal));
    };
    return out;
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
        /* 拷贝而不是借用源字符串字节：切片结果可独立存活，GC 无需追踪
         * 指向其他对象内部的字符串指针。 */
        return nbx_str_copy(s->bytes != NULL ? s->bytes + a : NULL, b - a);
    }
    if (v.tag == NB_TAG_ARR) {
        NbArr *src = (NbArr *)v.u.p;
        NbVal out;
        NbArr *dst;
        int64_t i;

        if (a < 0 || b < a || b > src->len) nb_panic_msg("slice: out of range");
        out = nb_arr_new(b - a);
        dst = (NbArr *)out.u.p;
        if (b > a)
            memcpy(dst->items, src->items + a, (size_t)(b - a) * sizeof(NbVal));
        return out;
    }
    nb_panic_fmt("slice: want str or arr, got %s", nbx_tag_name(v.tag));
    return nb_null();
}


/* -------------------------------------------------------------- *
 * 10. 迭代与 match
 * -------------------------------------------------------------- */

/* 识别 map 记录形状：keys/vals/slots/size。 */
static int nbx_iter_map(NbRec *r, NbArr **keys, int64_t *size) {
    int64_t ik, iv, is, iz;
    if (r == NULL || r->shape == NULL) return 0;
    ik = nbx_field_index(r, "keys", 4);
    iv = nbx_field_index(r, "vals", 4);
    is = nbx_field_index(r, "slots", 5);
    iz = nbx_field_index(r, "size", 4);
    if (ik < 0 || iv < 0 || is < 0 || iz < 0) return 0;
    if (r->vals[ik].tag != NB_TAG_ARR || r->vals[iz].tag != NB_TAG_INT) return 0;
    *keys = (NbArr *)r->vals[ik].u.p;
    *size = r->vals[iz].u.i;
    return 1;
}

/* 识别 vec 记录形状：blocks/size。 */
static int nbx_iter_vec(NbRec *r, NbArr **blocks, int64_t *size) {
    int64_t ib, iz;
    if (r == NULL || r->shape == NULL) return 0;
    ib = nbx_field_index(r, "blocks", 6);
    iz = nbx_field_index(r, "size", 4);
    if (ib < 0 || iz < 0) return 0;
    if (r->vals[ib].tag != NB_TAG_ARR || r->vals[iz].tag != NB_TAG_INT) return 0;
    *blocks = (NbArr *)r->vals[ib].u.p;
    *size = r->vals[iz].u.i;
    return 1;
}

/* for 的迭代长度：arr/str/map 键序列/vec，返回 int 值（09 §5.8 存进
 * NbVal 临时变量）。其它类型 panic。 */
NbVal nb_iter_len(NbVal v) {
    if (v.tag == NB_TAG_ARR) return nb_int(((NbArr *)v.u.p)->len);
    if (v.tag == NB_TAG_STR) return nb_int(((NbStr *)v.u.p)->len);
    if (v.tag == NB_TAG_REC) {
        NbRec *r = (NbRec *)v.u.p;
        NbArr *a;
        int64_t n;
        if (nbx_iter_map(r, &a, &n) == 1) return nb_int(n);
        if (nbx_iter_vec(r, &a, &n) == 1) return nb_int(n);
        nb_panic_msg("for: cannot iterate rec");
    }
    nb_panic_fmt("for: cannot iterate %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* for 的迭代取值：arr 给元素、str 给 int 字节、map 给键、vec 给元素；
 * 越界 panic。 */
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
    if (v.tag == NB_TAG_REC) {
        NbRec *r = (NbRec *)v.u.p;
        NbArr *a;
        int64_t n;
        if (nbx_iter_map(r, &a, &n) == 1) {
            if (i < 0 || i >= n || i >= a->len)
                nb_panic_msg("index out of range");
            return a->items[i];
        }
        if (nbx_iter_vec(r, &a, &n) == 1) {
            NbArr *blk;
            int64_t bi;
            int64_t off;
            if (i < 0 || i >= n) nb_panic_msg("index out of range");
            bi = i >> 5;
            off = i & 31;
            if (bi >= a->len) nb_panic_msg("index out of range");
            if (a->items[bi].tag != NB_TAG_ARR)
                nb_panic_msg("vec: invalid block");
            blk = (NbArr *)a->items[bi].u.p;
            if (off >= blk->len) nb_panic_msg("index out of range");
            return blk->items[off];
        }
        nb_panic_msg("for: cannot iterate rec");
    }
    nb_panic_fmt("for: cannot iterate %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* vec.push 快路径：直接读写 record[blocks,size]，避免语言层多次字段查找与
 * 除法取模；行为与 std/core/vec 原实现一致（按 32 元素分块）。 */
const NbShape *nbx_vsh = NULL;
int64_t nbx_vib = 0;
int64_t nbx_vis = 1;

void nbx_vec_push_slow(NbVal v, NbVal x) {
    NbRec *r = nbx_rec(v, "vec push");
    const NbShape *sh = r->shape;
    NbVal blocksv;
    NbVal sizev;
    int64_t s;
    int64_t bi;
    NbArr *blocks;

    if (NBX_UNLIKELY(sh != nbx_vsh)) {
        if (NBX_UNLIKELY(sh == NULL)) nb_panic_msg("vec push: record has no shape");
        nbx_vib = nbx_field_index(r, "blocks", 6);
        nbx_vis = nbx_field_index(r, "size", 4);
        if (nbx_vib < 0) nb_panic_msg("no such field: blocks");
        if (nbx_vis < 0) nb_panic_msg("no such field: size");
        nbx_vsh = sh;
    }
    blocksv = r->vals[nbx_vib];
    sizev = r->vals[nbx_vis];
    if (NBX_UNLIKELY(sizev.tag != NB_TAG_INT))
        nb_panic_fmt("vec push: want int, got %s", nbx_tag_name(sizev.tag));
    s = sizev.u.i;
    bi = s >> 5;
    blocks = nbx_arr(blocksv, "vec push");
    if (NBX_UNLIKELY(bi >= blocks->len)) {
        int64_t old_len = blocks->len;
        int64_t new_len = old_len > 0 ? old_len * 2 : 1;
        NbArr *ba;
        NbVal bigger;
        int64_t k;
        if (new_len <= bi) new_len = bi + 1;
        ba = nbx_arr_alloc(new_len);
        if (old_len > 0)
            memcpy(ba->items, blocks->items, (size_t)old_len * sizeof(NbVal));
        for (k = old_len; k < new_len; k++) {
            ba->items[k] = nb_null();
        }
        bigger.tag = NB_TAG_ARR;
        bigger.u.p = ba;
        r->vals[nbx_vib] = bigger;
        nbx_gc_wb(r, bigger);
        blocks = ba;
    }
    if (NBX_UNLIKELY(blocks->items[bi].tag != NB_TAG_ARR)) {
        NbArr *nb = nbx_arr_alloc(32);
        nbx_fill_vals(nb->items, 32, nb_null());
        blocks->items[bi] = nbx_arr_wrap(nb);
        nbx_gc_wb(blocks, blocks->items[bi]);
    }
    {
        NbArr *blk = nbx_arr(blocks->items[bi], "vec push");
        blk->items[s & 31] = x;
        nbx_gc_wb(blk, x);
    }
    r->vals[nbx_vis] = nb_int(s + 1);
}

/* array.get_or：arr/str 越界返回默认值，否则取元素（str 给字节码位）。 */
NbVal nb_array_get_or(NbVal av, NbVal iv, NbVal dv) {
    int64_t idx = nbx_int_arg(iv, "get_or");

    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        if (idx >= 0 && idx < a->len) return a->items[idx];
        return dv;
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        if (idx >= 0 && idx < s->len)
            return nb_int((unsigned char)s->bytes[idx]);
        return dv;
    }
    nb_panic_fmt("get_or: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

/* array.first_opt / last_opt：arr/str 空给 none，否则 some(首/尾元素)。 */
NbVal nb_array_first_opt(NbVal av) {
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        if (a->len > 0) return nbx_opt_val(1, a->items[0]);
        return nbx_opt_val(0, nb_null());
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        if (s->len > 0) return nbx_opt_val(1, nb_int((unsigned char)s->bytes[0]));
        return nbx_opt_val(0, nb_null());
    }
    nb_panic_fmt("first_opt: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

NbVal nb_array_last_opt(NbVal av) {
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        if (a->len > 0) return nbx_opt_val(1, a->items[a->len - 1]);
        return nbx_opt_val(0, nb_null());
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        if (s->len > 0)
            return nbx_opt_val(1, nb_int((unsigned char)s->bytes[s->len - 1]));
        return nbx_opt_val(0, nb_null());
    }
    nb_panic_fmt("last_opt: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

NbVal nb_array_is_empty(NbVal av) {
    if (av.tag == NB_TAG_ARR)
        return nb_int(((NbArr *)av.u.p)->len == 0);
    if (av.tag == NB_TAG_STR)
        return nb_int(((NbStr *)av.u.p)->len == 0);
    nb_panic_fmt("is_empty: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

/* array.reverse：原地反转数组元素（str 不可变，只接受 arr）。 */
void nb_array_reverse(NbVal av) {
    NbArr *a;
    int64_t i;
    int64_t j;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("reverse: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    i = 0;
    j = a->len - 1;
    while (i < j) {
        NbVal t = a->items[i];
        a->items[i] = a->items[j];
        a->items[j] = t;
        i++;
        j--;
    }
}

void nb_array_swap(NbVal av, NbVal iv, NbVal jv) {
    NbArr *a;
    int64_t i;
    int64_t j;
    NbVal t;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("swap: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    i = nbx_int_arg(iv, "swap");
    j = nbx_int_arg(jv, "swap");
    if (i < 0 || i >= a->len || j < 0 || j >= a->len)
        nb_panic_msg("swap: index out of range");
    t = a->items[i];
    a->items[i] = a->items[j];
    a->items[j] = t;
}

void nb_array_fill(NbVal av, NbVal v) {
    NbArr *a;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("fill: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    for (i = 0; i < a->len; i++) a->items[i] = v;
    nbx_gc_wb(a, v);
}

NbVal nb_array_index_of(NbVal av, NbVal v) {
    NbArr *a;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("index_of: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    for (i = 0; i < a->len; i++)
        if (nb_eq(a->items[i], v).u.i != 0) return nb_int(i);
    return nb_int(-1);
}

NbVal nb_array_last_index_of(NbVal av, NbVal v) {
    NbArr *a;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("last_index_of: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    for (i = a->len - 1; i >= 0; i--)
        if (nb_eq(a->items[i], v).u.i != 0) return nb_int(i);
    return nb_int(-1);
}

NbVal nb_array_contains(NbVal av, NbVal v) {
    NbVal r = nb_array_index_of(av, v);
    return nb_int(r.u.i >= 0);
}

NbVal nb_array_count(NbVal av, NbVal v) {
    NbArr *a;
    int64_t i;
    int64_t n = 0;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("count: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    for (i = 0; i < a->len; i++)
        if (nb_eq(a->items[i], v).u.i != 0) n++;
    return nb_int(n);
}

NbVal nb_array_copy(NbVal av) {
    NbArr *a;
    NbVal out;
    NbArr *d;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("copy: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    out = nb_arr_new(a->len);
    d = (NbArr *)out.u.p;
    for (i = 0; i < a->len; i++) d->items[i] = a->items[i];
    return out;
}

void nb_array_sort(NbVal av) {
    NbArr *a;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("sort: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    for (i = 1; i < a->len; i++) {
        NbVal key = a->items[i];
        int64_t j = i - 1;
        while (j >= 0 && nb_le(a->items[j], key).u.i == 0) {
            a->items[j + 1] = a->items[j];
            j--;
        }
        a->items[j + 1] = key;
    }
}

NbVal nb_array_first(NbVal av) {
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        if (a->len == 0) nb_panic_msg("first: empty");
        return a->items[0];
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        if (s->len == 0) nb_panic_msg("first: empty");
        return nb_int((unsigned char)s->bytes[0]);
    }
    nb_panic_fmt("first: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

NbVal nb_array_last(NbVal av) {
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        if (a->len == 0) nb_panic_msg("last: empty");
        return a->items[a->len - 1];
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        if (s->len == 0) nb_panic_msg("last: empty");
        return nb_int((unsigned char)s->bytes[s->len - 1]);
    }
    nb_panic_fmt("last: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

NbVal nb_array_min(NbVal av) {
    NbArr *a;
    NbVal m;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("min: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    if (a->len == 0) nb_panic_msg("min: empty");
    m = a->items[0];
    for (i = 1; i < a->len; i++)
        if (nb_lt(a->items[i], m).u.i != 0) m = a->items[i];
    return m;
}

NbVal nb_array_max(NbVal av) {
    NbArr *a;
    NbVal m;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("max: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    if (a->len == 0) nb_panic_msg("max: empty");
    m = a->items[0];
    for (i = 1; i < a->len; i++)
        if (nb_gt(a->items[i], m).u.i != 0) m = a->items[i];
    return m;
}

NbVal nb_array_sum(NbVal av) {
    NbArr *a;
    NbVal total;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("sum: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    if (a->len == 0) return nb_int(0);
    total = a->items[0];
    for (i = 1; i < a->len; i++) total = nb_add(total, a->items[i]);
    return total;
}

NbVal nb_array_find_opt(NbVal av, NbVal v) {
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        int64_t i;
        for (i = 0; i < a->len; i++)
            if (nb_eq(a->items[i], v).u.i != 0) return nbx_opt_val(1, a->items[i]);
        return nbx_opt_val(0, nb_null());
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        int64_t i;
        int64_t want = nbx_int_arg(v, "find_opt");
        for (i = 0; i < s->len; i++)
            if ((int64_t)(unsigned char)s->bytes[i] == want)
                return nbx_opt_val(1, nb_int(want));
        return nbx_opt_val(0, nb_null());
    }
    nb_panic_fmt("find_opt: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

NbVal nb_array_find_last_opt(NbVal av, NbVal v) {
    if (av.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)av.u.p;
        int64_t i;
        for (i = a->len - 1; i >= 0; i--)
            if (nb_eq(a->items[i], v).u.i != 0) return nbx_opt_val(1, a->items[i]);
        return nbx_opt_val(0, nb_null());
    }
    if (av.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)av.u.p;
        int64_t i;
        int64_t want = nbx_int_arg(v, "find_last_opt");
        for (i = s->len - 1; i >= 0; i--)
            if ((int64_t)(unsigned char)s->bytes[i] == want)
                return nbx_opt_val(1, nb_int(want));
        return nbx_opt_val(0, nb_null());
    }
    nb_panic_fmt("find_last_opt: want str or arr, got %s", nbx_tag_name(av.tag));
    return nb_null();
}

NbVal nb_array_concat(NbVal av, NbVal bv) {
    NbArr *a;
    NbArr *b;
    NbVal out;
    NbArr *d;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("concat: want arr, got %s", nbx_tag_name(av.tag));
    if (bv.tag != NB_TAG_ARR)
        nb_panic_fmt("concat: want arr, got %s", nbx_tag_name(bv.tag));
    a = (NbArr *)av.u.p;
    b = (NbArr *)bv.u.p;
    out = nb_arr_new(a->len + b->len);
    d = (NbArr *)out.u.p;
    for (i = 0; i < a->len; i++) d->items[i] = a->items[i];
    for (i = 0; i < b->len; i++) d->items[a->len + i] = b->items[i];
    return out;
}

NbVal nb_array_sorted(NbVal av) {
    NbArr *a;
    NbVal out;
    NbArr *d;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("sorted: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    out = nb_arr_new(a->len);
    d = (NbArr *)out.u.p;
    for (i = 0; i < a->len; i++) d->items[i] = a->items[i];
    for (i = 1; i < d->len; i++) {
        NbVal key = d->items[i];
        int64_t j = i - 1;
        while (j >= 0 && nb_le(d->items[j], key).u.i == 0) {
            d->items[j + 1] = d->items[j];
            j--;
        }
        d->items[j + 1] = key;
    }
    return out;
}

NbVal nb_array_reversed(NbVal av) {
    NbArr *a;
    NbVal out;
    NbArr *d;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("reversed: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    out = nb_arr_new(a->len);
    d = (NbArr *)out.u.p;
    for (i = 0; i < a->len; i++) d->items[i] = a->items[a->len - 1 - i];
    return out;
}

NbVal nb_array_product(NbVal av) {
    NbArr *a;
    NbVal total;
    int64_t i;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("product: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    if (a->len == 0) return nb_int(1);
    total = a->items[0];
    for (i = 1; i < a->len; i++) total = nb_mul(total, a->items[i]);
    return total;
}

static int64_t nbx_arr_unique_count(NbArr *a) {
    int64_t i;
    int64_t j;
    int64_t n = 0;
    for (i = 0; i < a->len; i++) {
        int dup = 0;
        for (j = 0; j < i; j++)
            if (nb_eq(a->items[j], a->items[i]).u.i != 0) { dup = 1; break; }
        if (!dup) n++;
    }
    return n;
}

NbVal nb_array_unique(NbVal av) {
    NbArr *a;
    NbVal out;
    NbArr *d;
    int64_t i;
    int64_t j;
    int64_t k = 0;
    if (av.tag != NB_TAG_ARR)
        nb_panic_fmt("unique: want arr, got %s", nbx_tag_name(av.tag));
    a = (NbArr *)av.u.p;
    out = nb_arr_new(nbx_arr_unique_count(a));
    d = (NbArr *)out.u.p;
    for (i = 0; i < a->len; i++) {
        int dup = 0;
        for (j = 0; j < i; j++)
            if (nb_eq(a->items[j], a->items[i]).u.i != 0) { dup = 1; break; }
        if (!dup) d->items[k++] = a->items[i];
    }
    return out;
}
