#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <math.h>

#ifndef NBRT_H
#define NBRT_H
#if defined(__GNUC__) || defined(__clang__)
#define NB_WEAK __attribute__((weak))
#else
#define NB_WEAK
#endif

#define NB_TAG_INT 0
#define NB_TAG_STR 1
#define NB_TAG_ARR 2
#define NB_TAG_REC 3
#define NB_TAG_FUNCTION 4
#define NB_TAG_NULL 5
#define NB_TAG_HANDLE 6
#define NB_TAG_FLOAT 7
#define NB_TAG_UNINIT (-1)

typedef struct NbVal NbVal;
typedef struct NScope NScope;

struct NbVal {
    int64_t tag;
    union {
        int64_t i;
        double f;
        void *p;
    } u;
};

typedef struct {
    char *bytes;
    int64_t len;
} NbStr;

typedef struct {
    int64_t len;
    NbVal *items;
} NbArr;

typedef struct NbShape {
    int64_t n;
    const char *const *names;
    const int64_t *klens;
    int64_t frozen;
} NbShape;

typedef struct {
    const NbShape *shape;
    NbVal *vals;
} NbRec;

typedef struct {
    void *code;
    NScope *env;
    int64_t arity;
} NbClosure;

typedef struct {
    void *p;
} NbHandle;

typedef struct {
    int64_t file;
    int64_t line;
    int64_t col;
} NbHere;

struct NScope {
    NScope *parent;
    int64_t n;
    NbVal *slots;
    const char *const *names;
    const uint8_t *frozen;
};

#if defined(__GNUC__) || defined(__clang__)
#define NBX_UNUSED __attribute__((unused))
#define NBX_NORETURN __attribute__((noreturn))
#define NBX_COLD __attribute__((cold))
#define NBX_ALWAYS_INLINE inline __attribute__((always_inline))
#define NBX_NOINLINE __attribute__((noinline))
#define NBX_LIKELY(x) __builtin_expect(!!(x), 1)
#define NBX_UNLIKELY(x) __builtin_expect(!!(x), 0)
#else
#define NBX_UNUSED
#define NBX_NORETURN
#define NBX_COLD
#define NBX_ALWAYS_INLINE inline
#define NBX_NOINLINE
#define NBX_LIKELY(x) (x)
#define NBX_UNLIKELY(x) (x)
#endif

#define NBX_LEAF static NBX_UNUSED NBX_ALWAYS_INLINE

extern NbHere nb_here;
extern const char *const nb_file_names[];
extern const int64_t nb_file_count;

NbVal nb_str(const char *bytes, int64_t len);

NbVal nb_is(NbVal a, NbVal b);
NbVal nb_in(NbVal a, NbVal b);

NScope *nb_scope_new(NScope *parent, int64_t n, const char *const *names,
                     const uint8_t *frozen);

NbVal nb_closure_new(void *code, NScope *env, int64_t arity);

NbVal nb_rec_new(int64_t n);
NbVal nb_rec_new_shape(const NbShape *shape);
NbVal nb_rec_new_shape_u(const NbShape *shape);
void nb_rec_key(NbVal rec, int64_t idx, const char *key, int64_t klen);
void nb_rec_put(NbVal rec, int64_t idx, NbVal v);
NbVal nb_arr_new(int64_t n);
NbVal nb_arr_new_u(int64_t n);
NbVal nb_is_str(NbVal v);
NbVal nb_is_int(NbVal v);
NbVal nb_is_float(NbVal v);
NbVal nb_is_arr(NbVal v);
NbVal nb_is_rec(NbVal v);
NbVal nb_is_null(NbVal v);
NbVal nb_is_function(NbVal v);
NbVal nb_is_num(NbVal v);
NbVal nb_is_handle(NbVal v);
void nb_arr_put(NbVal arr, int64_t idx, NbVal v);
NbVal nb_arr_grow(NbVal arr, NbVal n);
NbVal nb_keys(NbVal rec);

NbVal nb_iter_len(NbVal v);
NbVal nb_iter_at(NbVal v, NbVal idx);

int64_t nb_match_int(NbVal v, int64_t lit);
int64_t nb_match_float(NbVal v, double lit);
int64_t nb_match_str(NbVal v, const char *bytes, int64_t len);
int64_t nb_match_null(NbVal v);

void nb_panic_msg(const char *msg) NBX_NORETURN NBX_COLD;
void nb_panic_fmt(const char *fmt, ...) NBX_NORETURN NBX_COLD;
void nb_set_here(int64_t file, int64_t line, int64_t col);
void nb_startup(int argc, char **argv);

void nbx_want_tag(NbVal v, const char *want, const char *who)
    NBX_NORETURN NBX_COLD;
char *nbx_arg_str_slow(NbVal v, const char *who, size_t *len);
NbHandle *nbx_arg_handle_slow(NbVal v, const char *who);

NBX_LEAF int64_t nb_arg_int(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_INT)) nbx_want_tag(v, "int", who);
    return v.u.i;
}

NBX_LEAF double nb_arg_float(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_FLOAT)) nbx_want_tag(v, "float", who);
    return v.u.f;
}

NBX_LEAF const char *nb_arg_str(NbVal v, const char *who, size_t *len) {
    return nbx_arg_str_slow(v, who, len);
}

NBX_LEAF NbHandle *nb_arg_handle(NbVal v, const char *who) {
    if (NBX_LIKELY(v.tag == NB_TAG_HANDLE)) {
        NbHandle *h = (NbHandle *)v.u.p;
        if (NBX_LIKELY(h != NULL && h->p != NULL)) return h;
    }
    return nbx_arg_handle_slow(v, who);
}
NbVal nb_handle_or_null(void *p);
NbVal nb_handle_require(void *p, const char *who);
NbVal nb_handle_from(void *p);
void *nb_arena_zero(int64_t n);
NbVal nb_scalar_int(int64_t v);
NbVal nb_scalar_float(double v);
NbVal nb_scalar_str(const char *s);
char *nb_str_to_cstr(NbVal v);
char *nb_bytes_alloc(int64_t cap);
NbVal nb_str_take(char *bytes, int64_t len);
void nb_panic_arity(int64_t want, int64_t got);

NBX_LEAF void nb_arity(int64_t got, int64_t want) {
    if (NBX_UNLIKELY(got != want)) nb_panic_arity(want, got);
}
void nb_panic_status(const char *who, int64_t code);

NbVal nb_filled(NbVal n, NbVal v);
extern const NbShape *nbx_vsh;
extern int64_t nbx_vib;
extern int64_t nbx_vis;
void nbx_vec_push_slow(NbVal v, NbVal x);
NbVal nb_at_opt(NbVal v, NbVal idx);
NbVal nb_array_get_or(NbVal av, NbVal iv, NbVal dv);
NbVal nb_array_first_opt(NbVal av);
NbVal nb_array_last_opt(NbVal av);
NbVal nb_array_is_empty(NbVal av);
void nb_array_reverse(NbVal av);
void nb_array_swap(NbVal av, NbVal iv, NbVal jv);
void nb_array_fill(NbVal av, NbVal v);
NbVal nb_array_index_of(NbVal av, NbVal v);
NbVal nb_array_last_index_of(NbVal av, NbVal v);
NbVal nb_array_contains(NbVal av, NbVal v);
NbVal nb_array_count(NbVal av, NbVal v);
NbVal nb_array_copy(NbVal av);
void nb_array_sort(NbVal av);
NbVal nb_array_first(NbVal av);
NbVal nb_array_last(NbVal av);
NbVal nb_array_min(NbVal av);
NbVal nb_array_max(NbVal av);
NbVal nb_array_sum(NbVal av);
NbVal nb_array_find_opt(NbVal av, NbVal v);
NbVal nb_array_find_last_opt(NbVal av, NbVal v);
NbVal nb_array_product(NbVal av);
NbVal nb_array_concat(NbVal av, NbVal bv);
NbVal nb_array_sorted(NbVal av);
NbVal nb_array_reversed(NbVal av);
NbVal nb_array_unique(NbVal av);
NbVal nb_parse_int_opt(NbVal s);
NbVal nb_parse_float_opt(NbVal s);
NbVal nb_slice(NbVal v, NbVal from, NbVal to);
NbVal nb_join(NbVal arr, NbVal sep);
NbVal nb_join_n(NbVal arr, NbVal count, NbVal sep);
NbVal nb_character(NbVal n);
NbVal nb_from_bytes(NbVal arr, NbVal from, NbVal to);
NbVal nb_parse_float(NbVal s);
NbVal nb_to_string_float(NbVal f);
NbVal nb_int_to_string(NbVal x);
NbVal nb_value_to_string(NbVal v);
NbVal nb_vec_to_arr(NbVal blocks, NbVal size);
NbVal nb_format_ok(NbVal tpl, NbVal argc);
NbVal nb_format_fast(NbVal tpl, NbVal args, NbVal argc);
NbVal nb_format_values(NbVal tpl, NbVal args);
NbVal nb_to_float(NbVal v);
NbVal nb_to_int(NbVal v);
NbVal nb_file_exists(NbVal p);
NbVal nb_file_remove(NbVal p);
NbVal nb_file_size(NbVal p);
NbVal nb_file_rename(NbVal src, NbVal dst);
NbVal nb_read_fd(NbVal fd, NbVal max);
void nb_write_fd(NbVal fd, NbVal s);
int64_t nb_open(NbVal p, NbVal flags, NbVal mode);
void nb_close(NbVal fd);
NbVal nb_isatty(NbVal fd);
NbVal nb_environment(NbVal p);
NbVal nb_arguments(void);
NbVal nb_executable_path(void);
void nb_gc_enable(void);
void nb_gc_limit(int64_t bytes);
int64_t nb_gc_collect(void);
int64_t nb_gc_on(void);
int64_t nb_gc_live_bytes(void);
int64_t nb_gc_collections(void);
void nb_gc_add_globals(NbVal *const *roots, int64_t n);
void nb_gc_set_stack_base(void *p);
void nb_exit(NbVal code);
void nb_panic(NbVal v);
NbVal nb_type_of(NbVal v);

static inline NBX_UNUSED const char *nbx_tag_name(int64_t tag) {
    switch (tag) {
    case NB_TAG_INT: return "int";
    case NB_TAG_STR: return "str";
    case NB_TAG_ARR: return "arr";
    case NB_TAG_REC: return "rec";
    case NB_TAG_FUNCTION: return "function";
    case NB_TAG_NULL: return "null";
    case NB_TAG_HANDLE: return "handle";
    case NB_TAG_FLOAT: return "float";
    case NB_TAG_UNINIT: return "uninitialized";
    default: return "value";
    }
}

NBX_LEAF int nbx_is_ref(int64_t tag) {
    return tag == NB_TAG_ARR || tag == NB_TAG_REC
        || tag == NB_TAG_FUNCTION || tag == NB_TAG_HANDLE;
}

NBX_LEAF int nbx_is_num(NbVal v) {
    return v.tag == NB_TAG_INT || v.tag == NB_TAG_FLOAT;
}

NBX_LEAF double nbx_as_double(NbVal v) {
    return v.tag == NB_TAG_FLOAT ? v.u.f : (double)v.u.i;
}

static inline NBX_UNUSED void nbx_want_num(NbVal v, const char *op) {
    if (NBX_UNLIKELY(!nbx_is_num(v)))
        nb_panic_fmt("%s: want int or float, got %s", op, nbx_tag_name(v.tag));
}

NBX_LEAF void nbx_want_int(NbVal v, const char *op) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_INT))
        nb_panic_fmt("%s: want int, got %s", op, nbx_tag_name(v.tag));
}


static inline NBX_UNUSED int nbx_str_cmp(NbStr *a, NbStr *b) {
    int64_t n = a->len < b->len ? a->len : b->len;
    int c = 0;

    if (n > 0) c = memcmp(a->bytes, b->bytes, (size_t)n);
    if (c < 0) return -1;
    if (c > 0) return 1;
    if (a->len < b->len) return -1;
    if (a->len > b->len) return 1;
    return 0;
}

static inline NBX_UNUSED NbRec *nbx_rec(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_REC))
        nb_panic_fmt("%s: want rec, got %s", who, nbx_tag_name(v.tag));
    return (NbRec *)v.u.p;
}

static inline NBX_UNUSED void nbx_panic_compare(NbVal a, NbVal b) {
    nb_panic_fmt("cannot compare %s and %s",
                 nbx_tag_name(a.tag), nbx_tag_name(b.tag));
}

static inline NBX_UNUSED int64_t nbx_field_index(NbRec *r, const char *key, int64_t klen) {
    const NbShape *sh = r->shape;
    int64_t i;

    for (i = 0; i < sh->n; i++) {
        if (sh->klens[i] == klen
            && (klen == 0
                || (sh->names[i] != NULL
                    && (sh->names[i] == key
                        || memcmp(sh->names[i], key, (size_t)klen) == 0)))) {
            return i;
        }
    }
    return -1;
}

static NBX_UNUSED NBX_NORETURN void nbx_panic_no_field(const char *key, int64_t klen) {
    int64_t n = klen < 200 ? klen : 200;

    if (key != NULL && n > 0) nb_panic_fmt("no such field: %.*s", (int)n, key);
    nb_panic_msg("no such field:");
}

static inline NBX_UNUSED int64_t nbx_field_slot(NbRec *r, const char *key, int64_t klen) {
    int64_t i = nbx_field_index(r, key, klen);

    if (i < 0) nbx_panic_no_field(key, klen);
    return i;
}

static inline NBX_UNUSED void nbx_slots_uninit(NbVal *slots, int64_t n) {
    if (n > 0) memset(slots, 0xFF, (size_t)n * sizeof(NbVal));
}

static inline NBX_UNUSED NScope *nb_scope_stack(NScope *s, NScope *parent, NbVal *slots,
                                     int64_t n, const char *const *names,
                                     const uint8_t *frozen) {
    s->parent = parent;
    s->n = n;
    s->slots = slots;
    s->names = names;
    s->frozen = frozen;
    nbx_slots_uninit(slots, n);
    return s;
}

static inline NBX_UNUSED const char *nbx_slot_name(NScope *s, int64_t idx) {
    return s->names != NULL ? s->names[idx] : NULL;
}

NBX_LEAF NScope *nbx_scope_at(NScope *s, int64_t depth) {
    while (depth > 0) {
        if (s == NULL) nb_panic_msg("scope: null parent");
        s = s->parent;
        depth--;
    }
    if (s == NULL) nb_panic_msg("scope: null");
    return s;
}

static inline NBX_UNUSED void nbx_slot_index(NScope *s, int64_t idx) {
    if (idx < 0 || idx >= s->n)
        nb_panic_fmt("slot: index out of range: %lld", (long long)idx);
}

static NBX_UNUSED NBX_NORETURN void nbx_panic_slot_name(const char *what, const char *name) {
    if (name != NULL && name[0] != '\0') nb_panic_fmt("%s: %s", what, name);
    nb_panic_fmt("%s: (unnamed)", what);
}

static inline NBX_UNUSED NbVal nb_str_ref(NbStr *s) {
    NbVal v;
    v.tag = NB_TAG_STR;
    v.u.p = s;
    return v;
}

typedef NbVal (*NbxCode)(NScope *env, NbVal *argv, int64_t argc);

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_call_bad(int64_t why) {
    if (why == 0) nb_panic_msg("not a function");
    nb_panic_msg("not a function");
}

static inline NBX_UNUSED NbVal nb_call(NbVal f, NbVal *argv, int64_t argc) {
    NbClosure *c;

    if (NBX_UNLIKELY(f.tag != NB_TAG_FUNCTION)) nbx_call_bad(0);
    c = (NbClosure *)f.u.p;
    if (NBX_UNLIKELY(c == NULL || c->code == NULL)) nbx_call_bad(1);
    if (NBX_UNLIKELY(c->arity >= 0 && argc != c->arity))
        nb_panic_arity(c->arity, argc);
    return ((NbxCode)c->code)(c->env, argv, argc);
}

NBX_LEAF NbVal nb_int(int64_t i) {
    NbVal v;
    v.tag = NB_TAG_INT;
    v.u.i = i;
    return v;
}
static inline NBX_UNUSED void nb_vec_push(NbVal v, NbVal x) {
    if (NBX_LIKELY(v.tag == NB_TAG_REC)) {
        NbRec *r = (NbRec *)v.u.p;
        const NbShape *sh = r->shape;
        if (NBX_LIKELY(sh != NULL && sh == nbx_vsh)) {
            NbVal blocksv = r->vals[nbx_vib];
            NbVal sizev = r->vals[nbx_vis];
            if (NBX_LIKELY(sizev.tag == NB_TAG_INT && blocksv.tag == NB_TAG_ARR)) {
                int64_t s = sizev.u.i;
                int64_t bi = s >> 5;
                NbArr *blocks = (NbArr *)blocksv.u.p;
                if (NBX_LIKELY((uint64_t)bi < (uint64_t)blocks->len)) {
                    NbVal blkv = blocks->items[bi];
                    if (NBX_LIKELY(blkv.tag == NB_TAG_ARR)) {
                        ((NbArr *)blkv.u.p)->items[s & 31] = x;
                        r->vals[nbx_vis] = nb_int(s + 1);
                        return;
                    }
                }
            }
        }
    }
    nbx_vec_push_slow(v, x);
}

NBX_LEAF NbVal nb_has_field(NbVal rec, const char *key, int64_t klen) {
    if (NBX_UNLIKELY(rec.tag != NB_TAG_REC))
        nb_panic_fmt("has_field: want rec, got %s", nbx_tag_name(rec.tag));
    if (NBX_UNLIKELY(klen < 0))
        nb_panic_fmt("has_field: negative key length: %lld", (long long)klen);
    if (NBX_UNLIKELY(klen > 0 && key == NULL)) nb_panic_msg("has_field: null key");
    return nb_int(nbx_field_index((NbRec *)rec.u.p, key, klen) >= 0 ? 1 : 0);
}

NBX_LEAF NbVal nb_and(NbVal a, NbVal b) {
    nbx_want_int(a, "and");
    nbx_want_int(b, "and");
    return nb_int(a.u.i & b.u.i);
}

NBX_LEAF NbVal nb_or(NbVal a, NbVal b) {
    nbx_want_int(a, "or");
    nbx_want_int(b, "or");
    return nb_int(a.u.i | b.u.i);
}

NBX_LEAF NbVal nb_xor(NbVal a, NbVal b) {
    nbx_want_int(a, "xor");
    nbx_want_int(b, "xor");
    return nb_int(a.u.i ^ b.u.i);
}

NBX_LEAF NbVal nb_not_bits(NbVal a) {
    nbx_want_int(a, "not_bits");
    return nb_int(~a.u.i);
}

NBX_LEAF NbVal nb_shl(NbVal a, NbVal b) {
    nbx_want_int(a, "shl");
    nbx_want_int(b, "shl");
    return nb_int((int64_t)((uint64_t)a.u.i << (unsigned)(b.u.i & 63)));
}

NBX_LEAF NbVal nb_shr(NbVal a, NbVal b) {
    nbx_want_int(a, "shr");
    nbx_want_int(b, "shr");
    return nb_int(a.u.i >> (int)(b.u.i & 63));
}

NBX_LEAF NbVal nb_not(NbVal a) {
    nbx_want_int(a, "not");
    return nb_int(a.u.i == 0 ? 1 : 0);
}

NBX_LEAF NbVal nb_float(double f) {
    NbVal v;
    v.tag = NB_TAG_FLOAT;
    v.u.f = f;
    return v;
}

NBX_LEAF NbVal nb_null(void) {
    NbVal v;
    v.tag = NB_TAG_NULL;
    v.u.i = 0;
    return v;
}

NBX_LEAF NbVal nb_add(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT))
        return nb_int((int64_t)((uint64_t)a.u.i + (uint64_t)b.u.i));
    nbx_want_num(a, "add");
    nbx_want_num(b, "add");
    return nb_float(nbx_as_double(a) + nbx_as_double(b));
}

NBX_LEAF NbVal nb_sub(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT))
        return nb_int((int64_t)((uint64_t)a.u.i - (uint64_t)b.u.i));
    nbx_want_num(a, "sub");
    nbx_want_num(b, "sub");
    return nb_float(nbx_as_double(a) - nbx_as_double(b));
}

NBX_LEAF NbVal nb_mul(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT))
        return nb_int((int64_t)((uint64_t)a.u.i * (uint64_t)b.u.i));
    nbx_want_num(a, "mul");
    nbx_want_num(b, "mul");
    return nb_float(nbx_as_double(a) * nbx_as_double(b));
}

NBX_LEAF NbVal nb_negate(NbVal a) {
    if (a.tag == NB_TAG_INT) return nb_int((int64_t)(0u - (uint64_t)a.u.i));
    if (a.tag == NB_TAG_FLOAT) return nb_float(-a.u.f);
    nb_panic_fmt("negate: want int or float, got %s", nbx_tag_name(a.tag));
    return nb_null();
}

NBX_LEAF NbVal nb_lt(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT)) return nb_int(a.u.i < b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) < nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) < 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

NBX_LEAF NbVal nb_le(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i <= b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) <= nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) <= 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

NBX_LEAF NbVal nb_gt(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i > b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) > nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) > 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

NBX_LEAF NbVal nb_ge(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i >= b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) >= nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) >= 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

NBX_LEAF NbVal nb_eq(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)) {
        NbStr *sa = (NbStr *)a.u.p;
        NbStr *sb = (NbStr *)b.u.p;
        if (sa == sb) return nb_int(1);
        if (sa->len != sb->len) return nb_int(0);
        if (sa->bytes == sb->bytes) return nb_int(1);
        if (sa->len == 0) return nb_int(1);
        if (sa->len <= 16) {
            int64_t k;
            for (k = 0; k < sa->len; k++)
                if (sa->bytes[k] != sb->bytes[k]) return nb_int(0);
            return nb_int(1);
        }
        return nb_int(memcmp(sa->bytes, sb->bytes, (size_t)sa->len) == 0);
    }
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT))
        return nb_int(a.u.i == b.u.i);
    if (NBX_LIKELY(a.tag == b.tag)) {
        if (a.tag == NB_TAG_FLOAT) return nb_int(a.u.f == b.u.f);
        if (a.tag == NB_TAG_NULL) return nb_int(1);
        if (NBX_UNLIKELY(nbx_is_ref(a.tag))) nb_panic_msg("use is");
        return nb_int(0);
    }
    if (NBX_UNLIKELY(nbx_is_ref(a.tag) || nbx_is_ref(b.tag))) nb_panic_msg("use is");
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) == nbx_as_double(b));
    return nb_int(0);
}

NBX_LEAF NbVal nb_ne(NbVal a, NbVal b) {
    NbVal r = nb_eq(a, b);
    return nb_int(r.u.i == 0 ? 1 : 0);
}

NBX_LEAF int64_t nb_truth(NbVal a) {
    if (NBX_UNLIKELY(a.tag != NB_TAG_INT)) nb_panic_msg("condition must be int");
    return a.u.i != 0;
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_at_fail(NbVal v, NbVal idx) {
    if (idx.tag != NB_TAG_INT)
        nb_panic_fmt("at: want int, got %s", nbx_tag_name(idx.tag));
    if (v.tag == NB_TAG_STR || v.tag == NB_TAG_ARR)
        nb_panic_msg("index out of range");
    nb_panic_fmt("at: want str or arr, got %s", nbx_tag_name(v.tag));
}

NBX_LEAF NbVal nb_at(NbVal v, NbVal idx) {
    if (NBX_LIKELY(idx.tag == NB_TAG_INT)) {
        int64_t i = idx.u.i;
        if (NBX_LIKELY(v.tag == NB_TAG_ARR)) {
            NbArr *a = (NbArr *)v.u.p;
            if (NBX_LIKELY((uint64_t)i < (uint64_t)a->len)) return a->items[i];
        } else if (v.tag == NB_TAG_STR) {
            NbStr *s = (NbStr *)v.u.p;
            if (NBX_LIKELY((uint64_t)i < (uint64_t)s->len))
                return nb_int((int64_t)(unsigned char)s->bytes[i]);
        }
    }
    nbx_at_fail(v, idx);
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_at_i_fail(NbVal v) {
    if (v.tag == NB_TAG_STR || v.tag == NB_TAG_ARR)
        nb_panic_msg("index out of range");
    nb_panic_fmt("at: want str or arr, got %s", nbx_tag_name(v.tag));
}

NBX_LEAF NbVal nbx_at_i(NbVal v, int64_t i) {
    if (NBX_LIKELY(v.tag == NB_TAG_ARR)) {
        NbArr *a = (NbArr *)v.u.p;
        if (NBX_LIKELY((uint64_t)i < (uint64_t)a->len)) return a->items[i];
    } else if (v.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)v.u.p;
        if (NBX_LIKELY((uint64_t)i < (uint64_t)s->len))
            return nb_int((int64_t)(unsigned char)s->bytes[i]);
    }
    nbx_at_i_fail(v);
}

NBX_LEAF NbVal nbx_set_at_i(NbVal v, int64_t i, NbVal x) {
    NbArr *a;

    if (v.tag != NB_TAG_ARR)
        nb_panic_fmt("set_at: want arr, got %s", nbx_tag_name(v.tag));
    a = (NbArr *)v.u.p;
    if (i < 0 || i >= a->len) nb_panic_msg("index out of range");
    a->items[i] = x;
    return nb_null();
}

NBX_LEAF void nb_set_at(NbVal v, NbVal idx, NbVal x) {
    NbArr *a;
    int64_t i;

    if (v.tag != NB_TAG_ARR)
        nb_panic_fmt("set_at: want arr, got %s", nbx_tag_name(v.tag));
    if (idx.tag != NB_TAG_INT)
        nb_panic_fmt("set_at: want int, got %s", nbx_tag_name(idx.tag));
    a = (NbArr *)v.u.p;
    i = idx.u.i;
    if (i < 0 || i >= a->len) nb_panic_msg("index out of range");
    a->items[i] = x;
}

NBX_LEAF int nbx_key_eq(const NbShape *sh, int64_t i,
                        const char *key, int64_t klen) {
    if (sh->klens[i] != klen) return 0;
    if (klen == 0) return 1;
    if (sh->names[i] == NULL) return 0;
    if (sh->names[i] == key) return 1;
    return memcmp(sh->names[i], key, (size_t)klen) == 0;
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_field_c_fail(NbVal rec, const char *key, int64_t klen) {
    if (rec.tag != NB_TAG_REC)
        nb_panic_fmt("field: want rec, got %s", nbx_tag_name(rec.tag));
    if (klen < 0)
        nb_panic_fmt("field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("field: null key");
    nbx_panic_no_field(key, klen);
}

static NBX_COLD NBX_UNUSED NBX_NOINLINE NbVal nbx_field_c_lookup(NbVal rec, const char *key, int64_t klen, int64_t *cache) {
    NbRec *r = (NbRec *)rec.u.p;
    int64_t i;
    if (klen < 0)
        nb_panic_fmt("field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("field: null key");
    i = nbx_field_index(r, key, klen);
    if (i < 0) nbx_panic_no_field(key, klen);
    *cache = i;
    return r->vals[i];
}

NBX_LEAF NbVal nb_field_c(NbVal rec, const char *key,
                                          int64_t klen, int64_t *cache) {
    if (NBX_LIKELY(rec.tag == NB_TAG_REC)) {
        NbRec *r = (NbRec *)rec.u.p;
        const NbShape *sh = r->shape;
        int64_t i = *cache;
        if (NBX_LIKELY((uint64_t)i < (uint64_t)sh->n)) {
            const char *nm = sh->names[i];
            if (NBX_LIKELY(nm == key && key != NULL)) return r->vals[i];
            if (NBX_LIKELY(sh->klens[i] == klen)) {
                if (klen == 0) return r->vals[i];
                if (nm != NULL && key != NULL
                    && memcmp(nm, key, (size_t)klen) == 0)
                    return r->vals[i];
            }
        }
        return nbx_field_c_lookup(rec, key, klen, cache);
    }
    nbx_field_c_fail(rec, key, klen);
}

NBX_LEAF void nb_set_field_c(NbVal rec, const char *key,
                                             int64_t klen, NbVal v,
                                             int64_t *cache) {
    NbRec *r = nbx_rec(rec, "set_field");
    const NbShape *sh = r->shape;
    int64_t i;

    if (klen < 0)
        nb_panic_fmt("set_field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("set_field: null key");
    if (NBX_UNLIKELY(sh == NULL)) nbx_panic_no_field(key, klen);
    if (NBX_UNLIKELY(sh->frozen != 0))
        nb_panic_msg("immutable: module record");
    i = *cache;
    if (NBX_LIKELY(i >= 0 && i < sh->n) && nbx_key_eq(sh, i, key, klen)) {
        r->vals[i] = v;
        return;
    }
    i = nbx_field_slot(r, key, klen);
    *cache = i;
    r->vals[i] = v;
}

NBX_LEAF int64_t nbx_cmp_ib(int64_t op, int64_t a, NbVal b) {
    if (b.tag == NB_TAG_INT) {
        int64_t bi = b.u.i;
        if (op == 0) return a < bi;
        if (op == 1) return a <= bi;
        if (op == 2) return a > bi;
        if (op == 3) return a >= bi;
        return (op == 4) ? (a == bi) : (a != bi);
    }
    if (b.tag == NB_TAG_FLOAT) {
        double ad = (double)a;
        double bf = b.u.f;
        if (op == 0) return ad < bf;
        if (op == 1) return ad <= bf;
        if (op == 2) return ad > bf;
        if (op == 3) return ad >= bf;
        return (op == 4) ? (ad == bf) : (ad != bf);
    }
    if (op == 4 || op == 5) {
        if (nbx_is_ref(b.tag)) nb_panic_msg("use is");
        return (op == 5) ? 1 : 0;
    }
    nbx_panic_compare(nb_int(a), b);
    return 0;
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_len_i_fail(int64_t tag) {
    nb_panic_fmt("len: want str, arr or rec, got %s", nbx_tag_name(tag));
}

NBX_LEAF int64_t nbx_len_i(NbVal v) {
    if (NBX_LIKELY(v.tag == NB_TAG_ARR)) return ((NbArr *)v.u.p)->len;
    if (v.tag == NB_TAG_STR) return ((NbStr *)v.u.p)->len;
    if (v.tag == NB_TAG_REC) return ((NbRec *)v.u.p)->shape->n;
    nbx_len_i_fail(v.tag);
}

NBX_LEAF int64_t nbx_to_int_i(NbVal v) {
    double x;
    if (v.tag == NB_TAG_INT) return v.u.i;
    if (v.tag != NB_TAG_FLOAT)
        nb_panic_fmt("to_int: want int or float, got %s", nbx_tag_name(v.tag));
    x = v.u.f;
    if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0))
        nb_panic_msg("to_int: float out of int range");
    return (int64_t)x;
}

NBX_LEAF int64_t nbx_unbox_i(NbVal v) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_INT))
        nb_panic_fmt("want int, got %s", nbx_tag_name(v.tag));
    return v.u.i;
}

NBX_LEAF double nbx_unbox_f(NbVal v) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_FLOAT))
        nb_panic_fmt("want float, got %s", nbx_tag_name(v.tag));
    return v.u.f;
}

NBX_LEAF int64_t nbx_cast_fi(double x) {
    if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0))
        nb_panic_msg("cast: float out of int range");
    return (int64_t)x;
}

NBX_LEAF double nbx_cast_if(int64_t x) {
    return (double)x;
}

NBX_LEAF double nbx_to_float_d(NbVal v) {
    if (v.tag == NB_TAG_FLOAT) return v.u.f;
    if (v.tag == NB_TAG_INT) return (double)v.u.i;
    nb_panic_fmt("cast: want int or float, got %s", nbx_tag_name(v.tag));
    return 0.0;
}

static inline NBX_UNUSED NbVal nbx_cast_tag(NbVal v, int64_t tag, const char *want) {
    if (v.tag == NB_TAG_NULL) return v;
    if (v.tag != tag) nb_panic_fmt("cast: want %s, got %s", want, nbx_tag_name(v.tag));
    return v;
}

static inline NBX_UNUSED int64_t nbx_lget_i(int64_t v, uint8_t ok, const char *name) {
    if (NBX_UNLIKELY(!ok)) nb_panic_fmt("uninitialized: %s", name);
    return v;
}

static inline NBX_UNUSED double nbx_lget_f(double v, uint8_t ok, const char *name) {
    if (NBX_UNLIKELY(!ok)) nb_panic_fmt("uninitialized: %s", name);
    return v;
}

NBX_LEAF NbVal nbx_rec_val(NbRec *r) {
    NbVal v;
    v.tag = NB_TAG_REC;
    v.u.p = r;
    return v;
}

NBX_LEAF void nbx_rec_put_u(NbVal rec, int64_t k, NbVal v) {
    ((NbRec *)rec.u.p)->vals[k] = v;
}

NBX_LEAF void nbx_arr_put_u(NbVal arr, int64_t k, NbVal v) {
    ((NbArr *)arr.u.p)->items[k] = v;
}

static inline NBX_UNUSED void nbx_rec_set_at(NbVal rec, int64_t k, NbVal v) {
    NbRec *r;
    if (NBX_UNLIKELY(rec.tag != NB_TAG_REC))
        nb_panic_fmt("set_field: want rec, got %s", nbx_tag_name(rec.tag));
    r = (NbRec *)rec.u.p;
    if (NBX_UNLIKELY(r->shape == NULL || (uint64_t)k >= (uint64_t)r->shape->n))
        nb_panic_msg("no such field:");
    if (NBX_UNLIKELY(r->shape->frozen != 0))
        nb_panic_msg("immutable: module record");
    r->vals[k] = v;
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_rec_at_fail(NbVal rec) {
    if (rec.tag != NB_TAG_REC)
        nb_panic_fmt("field: want rec, got %s", nbx_tag_name(rec.tag));
    nb_panic_msg("no such field:");
}

NBX_LEAF NbVal nbx_rec_at(NbVal rec, int64_t k) {
    if (NBX_LIKELY(rec.tag == NB_TAG_REC))
        return ((NbRec *)rec.u.p)->vals[k];
    nbx_rec_at_fail(rec);
}

NBX_LEAF NbVal nb_field(NbVal rec, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "field");
    int64_t i;

    if (klen < 0) nb_panic_fmt("field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("field: null key");
    i = nbx_field_slot(r, key, klen);
    return r->vals[i];
}

NBX_LEAF void nb_set_field(NbVal rec, const char *key, int64_t klen, NbVal v) {
    NbRec *r = nbx_rec(rec, "set_field");
    int64_t i;

    if (klen < 0) nb_panic_fmt("set_field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("set_field: null key");
    if (NBX_UNLIKELY(r->shape != NULL && r->shape->frozen != 0))
        nb_panic_msg("immutable: module record");
    i = nbx_field_slot(r, key, klen);
    r->vals[i] = v;
}

static inline NBX_UNUSED NbVal nb_slot_get(NScope *s, int64_t depth, int64_t idx) {
    NbVal slot;

    s = nbx_scope_at(s, depth);
    nbx_slot_index(s, idx);
    slot = s->slots[idx];
    if (NBX_UNLIKELY(slot.tag == NB_TAG_UNINIT))
        nbx_panic_slot_name("uninitialized", nbx_slot_name(s, idx));
    return slot;
}

static inline NBX_UNUSED void nb_slot_set(NScope *s, int64_t depth, int64_t idx, NbVal v) {
    s = nbx_scope_at(s, depth);
    nbx_slot_index(s, idx);
    if (NBX_UNLIKELY(s->slots[idx].tag != NB_TAG_UNINIT && s->frozen[idx] != 0))
        nbx_panic_slot_name("immutable", nbx_slot_name(s, idx));
    s->slots[idx] = v;
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_lget_fail(const char *name) {
    nbx_panic_slot_name("uninitialized", name);
}

NBX_LEAF NbVal nbx_lget(NbVal *p, const char *name) {
    if (NBX_LIKELY(p->tag != NB_TAG_UNINIT)) return *p;
    nbx_lget_fail(name);
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_lset_ro_fail(const char *name) {
    nbx_panic_slot_name("immutable", name);
}

NBX_LEAF void nbx_lset_ro(NbVal *p, NbVal v, const char *name) {
    if (NBX_UNLIKELY(p->tag != NB_TAG_UNINIT)) nbx_lset_ro_fail(name);
    *p = v;
}

static NBX_COLD NBX_NORETURN NBX_UNUSED NBX_NOINLINE void nbx_sget_fail(NScope *s, int64_t idx) {
    nbx_panic_slot_name("uninitialized", nbx_slot_name(s, idx));
}

NBX_LEAF NbVal nbx_sget(NScope *s, int64_t depth, int64_t idx) {
    NbVal slot;

    if (NBX_UNLIKELY(depth != 0)) s = nbx_scope_at(s, depth);
    slot = s->slots[idx];
    if (NBX_UNLIKELY(slot.tag == NB_TAG_UNINIT)) nbx_sget_fail(s, idx);
    return slot;
}

NBX_LEAF void nbx_sset(NScope *s, int64_t depth, int64_t idx, NbVal v) {
    if (NBX_UNLIKELY(depth != 0)) s = nbx_scope_at(s, depth);
    s->slots[idx] = v;
}

NBX_LEAF NbVal nb_len(NbVal v) {
    if (NBX_LIKELY(v.tag == NB_TAG_ARR)) return nb_int(((NbArr *)v.u.p)->len);
    if (v.tag == NB_TAG_STR) return nb_int(((NbStr *)v.u.p)->len);
    if (v.tag == NB_TAG_REC) return nb_int(((NbRec *)v.u.p)->shape->n);
    nb_panic_fmt("len: want str, arr or rec, got %s", nbx_tag_name(v.tag));
}

NBX_LEAF NbVal nb_div(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT)) {
        int64_t x = a.u.i;
        int64_t y = b.u.i;
        if (NBX_UNLIKELY(y == 0)) nb_panic_msg("div by zero");
        if (NBX_UNLIKELY(x == INT64_MIN && y == -1)) return nb_int(INT64_MIN);
        return nb_int(x / y);
    }
    nbx_want_num(a, "div");
    nbx_want_num(b, "div");
    return nb_float(nbx_as_double(a) / nbx_as_double(b));
}

NBX_LEAF NbVal nb_mod(NbVal a, NbVal b) {
    if (NBX_LIKELY(a.tag == NB_TAG_INT && b.tag == NB_TAG_INT)) {
        if (NBX_UNLIKELY(b.u.i == 0)) nb_panic_msg("div by zero");
        if (NBX_UNLIKELY(a.u.i == INT64_MIN && b.u.i == -1)) return nb_int(0);
        return nb_int(a.u.i % b.u.i);
    }
    nbx_want_int(a, "mod");
    nbx_want_int(b, "mod");
    return nb_null();
}

#endif

const char *const nb_file_names[] = {"shapes", "std/core/array"};
const int64_t nb_file_count = 2;

static NbVal nb_mod_std_S_core_S_array;
static NbVal nb_mod_shapes;

static NbVal nbx_g_std_S_core_S_array_0 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_1 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_2 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_3 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_4 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_5 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_6 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_7 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_8 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_9 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_10 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_11 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_12 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_13 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_14 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_15 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_16 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_17 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_18 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_19 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_20 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_21 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_22 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_23 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_24 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_25 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_26 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_27 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_28 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_29 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_30 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_std_S_core_S_array_31 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_0 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_1 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_2 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_3 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_4 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_5 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_6 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_7 = {NB_TAG_UNINIT, {0}};
static NbVal nbx_g_shapes_8 = {NB_TAG_UNINIT, {0}};

static NbVal nb_c_std_S_core_S_array_g0(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_filled(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g1(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_len(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g2(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_at(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g3(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 3) nb_panic_arity(3, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal x2 = av[2];
    (void)(nb_set_at(x0, x1, x2));
    return nb_null();
}

static NbVal nb_c_std_S_core_S_array_g4(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 3) nb_panic_arity(3, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal x2 = av[2];
    NbVal rv = nb_slice(x0, x1, x2);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g5(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_arr_grow(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g6(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_at_opt(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g7(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 3) nb_panic_arity(3, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal x2 = av[2];
    NbVal rv = nb_array_get_or(x0, x1, x2);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g8(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_first_opt(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g9(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_last_opt(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g10(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_is_empty(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g11(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    (void)(nb_array_reverse(x0));
    return nb_null();
}

static NbVal nb_c_std_S_core_S_array_g12(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 3) nb_panic_arity(3, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal x2 = av[2];
    (void)(nb_array_swap(x0, x1, x2));
    return nb_null();
}

static NbVal nb_c_std_S_core_S_array_g13(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    (void)(nb_array_fill(x0, x1));
    return nb_null();
}

static NbVal nb_c_std_S_core_S_array_g14(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_index_of(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g15(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_last_index_of(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g16(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_contains(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g17(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_count(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g18(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_copy(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g19(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    (void)(nb_array_sort(x0));
    return nb_null();
}

static NbVal nb_c_std_S_core_S_array_g20(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_first(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g21(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_last(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g22(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_min(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g23(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_max(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g24(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_sum(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g25(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_find_opt(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g26(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_find_last_opt(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g27(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 2) nb_panic_arity(2, n);
    NbVal x0 = av[0];
    NbVal x1 = av[1];
    NbVal rv = nb_array_concat(x0, x1);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g28(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_sorted(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g29(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_reversed(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g30(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_product(x0);
    return rv;
}

static NbVal nb_c_std_S_core_S_array_g31(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    NbVal x0 = av[0];
    NbVal rv = nb_array_unique(x0);
    return rv;
}

static NbVal nb_c_shapes_g0(NScope *env, NbVal *av, int64_t n) {
    (void)env;
    if (n != 1) nb_panic_arity(1, n);
    double x0 = nb_arg_float(av[0], "sqrt");
    return nb_scalar_float((double)(sqrt(x0)));
}

static NbVal fn_0(NScope *env, NbVal *argv, int64_t argc);
static NbVal fn_1(NScope *env, NbVal *argv, int64_t argc);
static NbVal fn_2(NScope *env, NbVal *argv, int64_t argc);
static NbVal fn_3(NScope *env, NbVal *argv, int64_t argc);

static NbVal init_std_S_core_S_array(void) {
    NbVal t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11, t12, t13, t14, t15, t16, t17, t18, t19, t20, t21, t22, t23, t24, t25, t26, t27, t28, t29, t30, t31, t32;
    static const char *const nbx_nm_0[] = {"filled", "len", "at", "set_at", "slice", "grow", "at_opt", "get_or", "first_opt", "last_opt", "is_empty", "reverse", "swap", "fill", "index_of", "last_index_of", "contains", "count", "copy", "sort", "first", "last", "min", "max", "sum", "find_opt", "find_last_opt", "concat", "sorted", "reversed", "product", "unique"};
    static const uint8_t nbx_fr_0[] = {1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
    static const char *const nbx_shn_0[] = {"filled", "len", "at", "at_opt", "get_or", "first", "last", "min", "max", "sum", "product", "first_opt", "last_opt", "find_opt", "find_last_opt", "is_empty", "reverse", "reversed", "unique", "sort", "sorted", "swap", "fill", "index_of", "last_index_of", "contains", "count", "copy", "concat", "set_at", "slice", "grow"};
    static const int64_t nbx_shk_0[] = {6, 3, 2, 6, 6, 5, 4, 3, 3, 3, 7, 9, 8, 8, 13, 8, 7, 8, 6, 4, 6, 4, 4, 8, 13, 8, 5, 4, 6, 6, 5, 4};
    static const NbShape nbx_shd_0 = {32, nbx_shn_0, nbx_shk_0, 1};
    NScope *cur = nb_scope_new(NULL, 32, nbx_nm_0, nbx_fr_0);
    (void)cur;
    nb_set_here(1, 12, 1);
    t0 = nb_closure_new((void *)nb_c_std_S_core_S_array_g0, cur, 2);
    nbx_g_std_S_core_S_array_0 = t0;
    nb_set_here(1, 13, 1);
    t1 = nb_closure_new((void *)nb_c_std_S_core_S_array_g1, cur, 1);
    nbx_g_std_S_core_S_array_1 = t1;
    nb_set_here(1, 14, 1);
    t2 = nb_closure_new((void *)nb_c_std_S_core_S_array_g2, cur, 2);
    nbx_g_std_S_core_S_array_2 = t2;
    nb_set_here(1, 15, 1);
    t3 = nb_closure_new((void *)nb_c_std_S_core_S_array_g3, cur, 3);
    nbx_g_std_S_core_S_array_3 = t3;
    nb_set_here(1, 16, 1);
    t4 = nb_closure_new((void *)nb_c_std_S_core_S_array_g4, cur, 3);
    nbx_g_std_S_core_S_array_4 = t4;
    nb_set_here(1, 17, 1);
    t5 = nb_closure_new((void *)nb_c_std_S_core_S_array_g5, cur, 2);
    nbx_g_std_S_core_S_array_5 = t5;
    nb_set_here(1, 20, 1);
    t6 = nb_closure_new((void *)nb_c_std_S_core_S_array_g6, cur, 2);
    nbx_g_std_S_core_S_array_6 = t6;
    nb_set_here(1, 24, 1);
    t7 = nb_closure_new((void *)nb_c_std_S_core_S_array_g7, cur, 3);
    nbx_g_std_S_core_S_array_7 = t7;
    nb_set_here(1, 26, 1);
    t8 = nb_closure_new((void *)nb_c_std_S_core_S_array_g8, cur, 1);
    nbx_g_std_S_core_S_array_8 = t8;
    nb_set_here(1, 27, 1);
    t9 = nb_closure_new((void *)nb_c_std_S_core_S_array_g9, cur, 1);
    nbx_g_std_S_core_S_array_9 = t9;
    nb_set_here(1, 29, 1);
    t10 = nb_closure_new((void *)nb_c_std_S_core_S_array_g10, cur, 1);
    nbx_g_std_S_core_S_array_10 = t10;
    nb_set_here(1, 31, 1);
    t11 = nb_closure_new((void *)nb_c_std_S_core_S_array_g11, cur, 1);
    nbx_g_std_S_core_S_array_11 = t11;
    nb_set_here(1, 33, 1);
    t12 = nb_closure_new((void *)nb_c_std_S_core_S_array_g12, cur, 3);
    nbx_g_std_S_core_S_array_12 = t12;
    nb_set_here(1, 34, 1);
    t13 = nb_closure_new((void *)nb_c_std_S_core_S_array_g13, cur, 2);
    nbx_g_std_S_core_S_array_13 = t13;
    nb_set_here(1, 36, 1);
    t14 = nb_closure_new((void *)nb_c_std_S_core_S_array_g14, cur, 2);
    nbx_g_std_S_core_S_array_14 = t14;
    nb_set_here(1, 37, 1);
    t15 = nb_closure_new((void *)nb_c_std_S_core_S_array_g15, cur, 2);
    nbx_g_std_S_core_S_array_15 = t15;
    nb_set_here(1, 38, 1);
    t16 = nb_closure_new((void *)nb_c_std_S_core_S_array_g16, cur, 2);
    nbx_g_std_S_core_S_array_16 = t16;
    nb_set_here(1, 40, 1);
    t17 = nb_closure_new((void *)nb_c_std_S_core_S_array_g17, cur, 2);
    nbx_g_std_S_core_S_array_17 = t17;
    nb_set_here(1, 41, 1);
    t18 = nb_closure_new((void *)nb_c_std_S_core_S_array_g18, cur, 1);
    nbx_g_std_S_core_S_array_18 = t18;
    nb_set_here(1, 43, 1);
    t19 = nb_closure_new((void *)nb_c_std_S_core_S_array_g19, cur, 1);
    nbx_g_std_S_core_S_array_19 = t19;
    nb_set_here(1, 45, 1);
    t20 = nb_closure_new((void *)nb_c_std_S_core_S_array_g20, cur, 1);
    nbx_g_std_S_core_S_array_20 = t20;
    nb_set_here(1, 46, 1);
    t21 = nb_closure_new((void *)nb_c_std_S_core_S_array_g21, cur, 1);
    nbx_g_std_S_core_S_array_21 = t21;
    nb_set_here(1, 48, 1);
    t22 = nb_closure_new((void *)nb_c_std_S_core_S_array_g22, cur, 1);
    nbx_g_std_S_core_S_array_22 = t22;
    nb_set_here(1, 49, 1);
    t23 = nb_closure_new((void *)nb_c_std_S_core_S_array_g23, cur, 1);
    nbx_g_std_S_core_S_array_23 = t23;
    nb_set_here(1, 51, 1);
    t24 = nb_closure_new((void *)nb_c_std_S_core_S_array_g24, cur, 1);
    nbx_g_std_S_core_S_array_24 = t24;
    nb_set_here(1, 53, 1);
    t25 = nb_closure_new((void *)nb_c_std_S_core_S_array_g25, cur, 2);
    nbx_g_std_S_core_S_array_25 = t25;
    nb_set_here(1, 55, 1);
    t26 = nb_closure_new((void *)nb_c_std_S_core_S_array_g26, cur, 2);
    nbx_g_std_S_core_S_array_26 = t26;
    nb_set_here(1, 57, 1);
    t27 = nb_closure_new((void *)nb_c_std_S_core_S_array_g27, cur, 2);
    nbx_g_std_S_core_S_array_27 = t27;
    nb_set_here(1, 59, 1);
    t28 = nb_closure_new((void *)nb_c_std_S_core_S_array_g28, cur, 1);
    nbx_g_std_S_core_S_array_28 = t28;
    nb_set_here(1, 61, 1);
    t29 = nb_closure_new((void *)nb_c_std_S_core_S_array_g29, cur, 1);
    nbx_g_std_S_core_S_array_29 = t29;
    nb_set_here(1, 63, 1);
    t30 = nb_closure_new((void *)nb_c_std_S_core_S_array_g30, cur, 1);
    nbx_g_std_S_core_S_array_30 = t30;
    nb_set_here(1, 65, 1);
    t31 = nb_closure_new((void *)nb_c_std_S_core_S_array_g31, cur, 1);
    nbx_g_std_S_core_S_array_31 = t31;
    t32 = nb_rec_new_shape_u(&nbx_shd_0);
    nbx_rec_put_u(t32, 0, nbx_g_std_S_core_S_array_0);
    nbx_rec_put_u(t32, 1, nbx_g_std_S_core_S_array_1);
    nbx_rec_put_u(t32, 2, nbx_g_std_S_core_S_array_2);
    nbx_rec_put_u(t32, 3, nbx_g_std_S_core_S_array_6);
    nbx_rec_put_u(t32, 4, nbx_g_std_S_core_S_array_7);
    nbx_rec_put_u(t32, 5, nbx_g_std_S_core_S_array_20);
    nbx_rec_put_u(t32, 6, nbx_g_std_S_core_S_array_21);
    nbx_rec_put_u(t32, 7, nbx_g_std_S_core_S_array_22);
    nbx_rec_put_u(t32, 8, nbx_g_std_S_core_S_array_23);
    nbx_rec_put_u(t32, 9, nbx_g_std_S_core_S_array_24);
    nbx_rec_put_u(t32, 10, nbx_g_std_S_core_S_array_30);
    nbx_rec_put_u(t32, 11, nbx_g_std_S_core_S_array_8);
    nbx_rec_put_u(t32, 12, nbx_g_std_S_core_S_array_9);
    nbx_rec_put_u(t32, 13, nbx_g_std_S_core_S_array_25);
    nbx_rec_put_u(t32, 14, nbx_g_std_S_core_S_array_26);
    nbx_rec_put_u(t32, 15, nbx_g_std_S_core_S_array_10);
    nbx_rec_put_u(t32, 16, nbx_g_std_S_core_S_array_11);
    nbx_rec_put_u(t32, 17, nbx_g_std_S_core_S_array_29);
    nbx_rec_put_u(t32, 18, nbx_g_std_S_core_S_array_31);
    nbx_rec_put_u(t32, 19, nbx_g_std_S_core_S_array_19);
    nbx_rec_put_u(t32, 20, nbx_g_std_S_core_S_array_28);
    nbx_rec_put_u(t32, 21, nbx_g_std_S_core_S_array_12);
    nbx_rec_put_u(t32, 22, nbx_g_std_S_core_S_array_13);
    nbx_rec_put_u(t32, 23, nbx_g_std_S_core_S_array_14);
    nbx_rec_put_u(t32, 24, nbx_g_std_S_core_S_array_15);
    nbx_rec_put_u(t32, 25, nbx_g_std_S_core_S_array_16);
    nbx_rec_put_u(t32, 26, nbx_g_std_S_core_S_array_17);
    nbx_rec_put_u(t32, 27, nbx_g_std_S_core_S_array_18);
    nbx_rec_put_u(t32, 28, nbx_g_std_S_core_S_array_27);
    nbx_rec_put_u(t32, 29, nbx_g_std_S_core_S_array_3);
    nbx_rec_put_u(t32, 30, nbx_g_std_S_core_S_array_4);
    nbx_rec_put_u(t32, 31, nbx_g_std_S_core_S_array_5);
    nb_mod_std_S_core_S_array = t32;
    return t32;
}

static NbVal fn_0(NScope *env, NbVal *argv, int64_t argc) {
    NbVal t0, t1;
    static const char *const nbx_nm_0[] = {"n"};
    static const uint8_t nbx_fr_0[] = {1};
    NScope *cur = nb_scope_new(env, 1, nbx_nm_0, nbx_fr_0);
    (void)cur;
    nb_arity(argc, 1);
    nbx_sset(cur, 0, 0, argv[0]);
    nb_set_here(0, 26, 3);
    t1 = nb_closure_new((void *)fn_1, cur, 1);
    t0 = t1;
    return t0;
}

static NbVal fn_1(NScope *env, NbVal *argv, int64_t argc) {
    NbVal t0, t1;
    NbVal nbx_lv_1_0;
    NScope nbx_sc_0;
    NScope *cur = nb_scope_stack(&nbx_sc_0, env, NULL, 0, NULL, NULL);
    (void)cur;
    nb_arity(argc, 1);
    nbx_lv_1_0 = argv[0];
    nb_set_here(0, 26, 17);
    t1 = nb_add(nbx_lv_1_0, nbx_sget(cur, 1, 0));
    t0 = t1;
    return t0;
}

static NbVal fn_2(NScope *env, NbVal *argv, int64_t argc) {
    NbVal t0, t1, t2;
    NbVal nbx_lv_2_0;
    int64_t nbx_lv_2_1 = 0;
    int64_t nbx_lv_2_2 = 0;
    NScope nbx_sc_0;
    NScope *cur = nb_scope_stack(&nbx_sc_0, env, NULL, 0, NULL, NULL);
    (void)cur;
    nb_arity(argc, 1);
    nbx_lv_2_0 = argv[0];
    nb_set_here(0, 31, 3);
    nbx_lv_2_1 = 0LL;
    nb_set_here(0, 32, 3);
    nbx_lv_2_2 = 0LL;
    nb_set_here(0, 33, 3);
    t2 = nb_null();
    L0:;
    if (!(nbx_cmp_ib(0, nbx_lv_2_2, nbx_lv_2_0))) goto L1;
    nb_set_here(0, 34, 5);
    nbx_lv_2_1 = ((int64_t)((uint64_t)(nbx_lv_2_1) + (uint64_t)(nbx_lv_2_2)));
    nb_set_here(0, 35, 5);
    nbx_lv_2_2 = ((int64_t)((uint64_t)(nbx_lv_2_2) + (uint64_t)(1LL)));
    t1 = nb_null();
    (void)t1;
    goto L0;
    L1:;
    (void)t2;
    nb_set_here(0, 37, 3);
    t0 = nb_int(nbx_lv_2_1);
    return t0;
}

static NbVal fn_3(NScope *env, NbVal *argv, int64_t argc) {
    NbVal t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11, t12, t13, t14, t15, t16, t17, t18, t19;
    NbVal a0[1];
    NbVal a1[2];
    NbVal a2[1];
    NbVal a3[1];
    NbVal a4[1];
    NbVal a5[1];
    static NbStr nbx_lit_0 = {(char *)"nblang", 6};
    static const char *const nbx_shn_0[] = {"name", "value"};
    static const int64_t nbx_shk_0[] = {4, 5};
    static const NbShape nbx_shd_0 = {2, nbx_shn_0, nbx_shk_0, 0};
    static const char *const nbx_nm_0[] = {"x"};
    static const uint8_t nbx_fr_0[] = {1};
    static const char *const nbx_shn_1[] = {"a", "b", "c", "d", "e", "f", "g", "h", "i"};
    static const int64_t nbx_shk_1[] = {1, 1, 1, 1, 1, 1, 1, 1, 1};
    static const NbShape nbx_shd_1 = {9, nbx_shn_1, nbx_shk_1, 0};
    NbVal nbx_lv_3_0 = {NB_TAG_UNINIT, {0}};
    NbVal nbx_lv_3_1 = {NB_TAG_UNINIT, {0}};
    NbVal nbx_lv_3_2 = {NB_TAG_UNINIT, {0}};
    int64_t nbx_lv_3_3 = 0;
    NbVal nbx_lv_3_4 = {NB_TAG_UNINIT, {0}};
    NbVal nbx_lv_3_5 = {NB_TAG_UNINIT, {0}};
    NbVal nbx_lb_1_0 = {NB_TAG_UNINIT, {0}};
    NbVal nbx_lb_1_1 = {NB_TAG_UNINIT, {0}};
    NScope nbx_sc_0;
    NScope nbx_sc_1;
    NbVal nbx_sl_1[1];
    NScope nbx_sc_2;
    NScope *cur = nb_scope_stack(&nbx_sc_2, env, NULL, 0, NULL, NULL);
    (void)cur;
    (void)argv;
    nb_arity(argc, 0);
    nb_set_here(0, 42, 3);
    nb_set_here(0, 42, 17);
    t1 = nb_int(((int64_t)((uint64_t)(1LL) + (uint64_t)(2LL))));
    nbx_lv_3_0 = t1;
    nb_set_here(0, 45, 3);
    NScope *save0 = cur;
    cur = nb_scope_stack(&nbx_sc_0, save0, NULL, 0, NULL, NULL);
    nbx_lb_1_0.tag = NB_TAG_UNINIT;
    nbx_lb_1_1.tag = NB_TAG_UNINIT;
    nb_set_here(0, 46, 5);
    nbx_lb_1_0 = nb_int(10LL);
    nb_set_here(0, 47, 5);
    nbx_lb_1_1 = nb_int(20LL);
    nb_set_here(0, 48, 5);
    t3 = nb_add(nbx_lb_1_1, nbx_lb_1_0);
    nbx_lb_1_1 = t3;
    nb_set_here(0, 49, 5);
    t2 = nbx_lb_1_1;
    cur = save0;
    nbx_lv_3_1 = t2;
    nb_set_here(0, 53, 3);
    t4 = nb_rec_new_shape_u(&nbx_shd_0);
    nbx_rec_put_u(t4, 0, nb_str_ref(&nbx_lit_0));
    nbx_rec_put_u(t4, 1, nb_int(7LL));
    nbx_lv_3_2 = t4;
    nb_set_here(0, 54, 3);
    t5 = nb_add(nbx_rec_at(nbx_lv_3_2, 1), nb_int(1LL));
    nbx_rec_set_at(nbx_lv_3_2, 1, t5);
    nb_set_here(0, 57, 3);
    nbx_lv_3_3 = 0LL;
    nb_set_here(0, 58, 3);
    t6 = nb_iter_len(nbx_g_shapes_5);
    t7 = nb_int(0);
    t11 = nb_null();
    L0:;
    if (t7.u.i >= t6.u.i) goto L2;
    t8 = nb_iter_at(nbx_g_shapes_5, t7);
    NScope *save1 = cur;
    cur = nb_scope_stack(&nbx_sc_1, save1, nbx_sl_1, 1, nbx_nm_0, nbx_fr_0);
    nbx_sset(cur, 0, 0, t8);
    nb_set_here(0, 59, 5);
    if (!nb_match_int(nbx_sget(cur, 0, 0), 2LL)) goto L5;
    t9 = nb_int(2LL);
    goto L4;
    L5:;
    t9 = nb_int(1LL);
    goto L4;
    t9 = nb_null();
    L4:;
    t10 = nb_add(nb_int(nbx_lv_3_3), t9);
    nbx_lv_3_3 = nbx_unbox_i(t10);
    cur = save1;
    t7 = nb_add(t7, nb_int(1));
    goto L0;
    L2:;
    (void)t11;
    nb_set_here(0, 61, 3);
    a0[0] = nbx_g_shapes_5;
    t12 = nb_call(nbx_g_shapes_1, a0, 1);
    a1[0] = nbx_g_shapes_5;
    a1[1] = nb_int(0LL);
    t13 = nb_call(nbx_g_shapes_2, a1, 2);
    t14 = nb_add(t12, t13);
    nbx_lv_3_4 = t14;
    nb_set_here(0, 63, 3);
    a2[0] = nb_int(5LL);
    t15 = fn_0(NULL, a2, 1);
    nbx_lv_3_5 = t15;
    nb_set_here(0, 64, 3);
    a3[0] = nb_int(1LL);
    t16 = nb_call(nbx_lv_3_5, a3, 1);
    a4[0] = nb_int(4LL);
    t17 = fn_2(NULL, a4, 1);
    a5[0] = nb_float(9);
    t18 = nb_c_shapes_g0(NULL, a5, 1);
    t19 = nb_rec_new_shape_u(&nbx_shd_1);
    nbx_rec_put_u(t19, 0, nbx_lv_3_0);
    nbx_rec_put_u(t19, 1, nbx_lv_3_1);
    nbx_rec_put_u(t19, 2, nbx_lv_3_2);
    nbx_rec_put_u(t19, 3, nb_int(nbx_lv_3_3));
    nbx_rec_put_u(t19, 4, nbx_lv_3_4);
    nbx_rec_put_u(t19, 5, t16);
    nbx_rec_put_u(t19, 6, t17);
    nbx_rec_put_u(t19, 7, t18);
    nbx_rec_put_u(t19, 8, nbx_g_shapes_4);
    t0 = t19;
    return t0;
}

static NbVal init_shapes(void) {
    NbVal t0, t1, t2, t3, t4, t5;
    static const char *const nbx_nm_0[] = {"array", "len", "at", "sqrt", "greeting", "table", "make_adder", "sum_to", "main"};
    static const uint8_t nbx_fr_0[] = {1, 1, 1, 1, 1, 1, 1, 1, 1};
    static NbStr nbx_lit_0 = {(char *)"hello", 5};
    static const char *const nbx_shn_0[] = {"main", "greeting", "sum_to"};
    static const int64_t nbx_shk_0[] = {4, 8, 6};
    static const NbShape nbx_shd_0 = {3, nbx_shn_0, nbx_shk_0, 1};
    NScope *cur = nb_scope_new(NULL, 9, nbx_nm_0, nbx_fr_0);
    (void)cur;
    nb_set_here(0, 13, 1);
    nbx_g_shapes_0 = nb_mod_std_S_core_S_array;
    nb_set_here(0, 14, 1);
    nbx_g_shapes_1 = nbx_rec_at(nbx_g_shapes_0, 1);
    nb_set_here(0, 15, 1);
    nbx_g_shapes_2 = nbx_rec_at(nbx_g_shapes_0, 2);
    nb_set_here(0, 18, 1);
    t0 = nb_closure_new((void *)nb_c_shapes_g0, cur, 1);
    nbx_g_shapes_3 = t0;
    nb_set_here(0, 21, 1);
    nbx_g_shapes_4 = nb_str_ref(&nbx_lit_0);
    nb_set_here(0, 22, 1);
    t1 = nb_arr_new_u(3);
    nbx_arr_put_u(t1, 0, nb_int(1LL));
    nbx_arr_put_u(t1, 1, nb_int(2LL));
    nbx_arr_put_u(t1, 2, nb_int(3LL));
    nbx_g_shapes_5 = t1;
    nb_set_here(0, 25, 1);
    t2 = nb_closure_new((void *)fn_0, cur, 1);
    nbx_g_shapes_6 = t2;
    nb_set_here(0, 30, 1);
    t3 = nb_closure_new((void *)fn_2, cur, 1);
    nbx_g_shapes_7 = t3;
    nb_set_here(0, 40, 1);
    t4 = nb_closure_new((void *)fn_3, cur, 0);
    nbx_g_shapes_8 = t4;
    t5 = nb_rec_new_shape_u(&nbx_shd_0);
    nbx_rec_put_u(t5, 0, nbx_g_shapes_8);
    nbx_rec_put_u(t5, 1, nbx_g_shapes_4);
    nbx_rec_put_u(t5, 2, nbx_g_shapes_7);
    nb_mod_shapes = t5;
    return t5;
}

static NbVal *const nbx_globals[] = {&nb_mod_std_S_core_S_array, &nbx_g_std_S_core_S_array_0, &nbx_g_std_S_core_S_array_1, &nbx_g_std_S_core_S_array_2, &nbx_g_std_S_core_S_array_3, &nbx_g_std_S_core_S_array_4, &nbx_g_std_S_core_S_array_5, &nbx_g_std_S_core_S_array_6, &nbx_g_std_S_core_S_array_7, &nbx_g_std_S_core_S_array_8, &nbx_g_std_S_core_S_array_9, &nbx_g_std_S_core_S_array_10, &nbx_g_std_S_core_S_array_11, &nbx_g_std_S_core_S_array_12, &nbx_g_std_S_core_S_array_13, &nbx_g_std_S_core_S_array_14, &nbx_g_std_S_core_S_array_15, &nbx_g_std_S_core_S_array_16, &nbx_g_std_S_core_S_array_17, &nbx_g_std_S_core_S_array_18, &nbx_g_std_S_core_S_array_19, &nbx_g_std_S_core_S_array_20, &nbx_g_std_S_core_S_array_21, &nbx_g_std_S_core_S_array_22, &nbx_g_std_S_core_S_array_23, &nbx_g_std_S_core_S_array_24, &nbx_g_std_S_core_S_array_25, &nbx_g_std_S_core_S_array_26, &nbx_g_std_S_core_S_array_27, &nbx_g_std_S_core_S_array_28, &nbx_g_std_S_core_S_array_29, &nbx_g_std_S_core_S_array_30, &nbx_g_std_S_core_S_array_31, &nb_mod_shapes, &nbx_g_shapes_0, &nbx_g_shapes_1, &nbx_g_shapes_2, &nbx_g_shapes_3, &nbx_g_shapes_4, &nbx_g_shapes_5, &nbx_g_shapes_6, &nbx_g_shapes_7, &nbx_g_shapes_8};

int main(int argc, char **argv) {
    nb_startup(argc, argv);
    nb_gc_set_stack_base(&argc);
    nb_gc_add_globals(nbx_globals, 43);
    init_std_S_core_S_array();
    init_shapes();
    nb_call(nb_field(nb_mod_shapes, "main", 4), NULL, 0);
    return 0;
}
