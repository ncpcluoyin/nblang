#include <stdint.h>
#include <stddef.h>
#include <string.h>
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
        uint64_t u;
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
static inline NBX_UNUSED int64_t nbx_trunc_i8(int64_t v) { return (int64_t)(int8_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_i16(int64_t v) { return (int64_t)(int16_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_i32(int64_t v) { return (int64_t)(int32_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_i64(int64_t v) { return v; }
static inline NBX_UNUSED int64_t nbx_trunc_isize(int64_t v) { return (int64_t)(ptrdiff_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_u8(int64_t v) { return (int64_t)(uint8_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_u16(int64_t v) { return (int64_t)(uint16_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_u32(int64_t v) { return (int64_t)(uint32_t)v; }
static inline NBX_UNUSED uint64_t nbx_trunc_u64(int64_t v) { return (uint64_t)v; }
static inline NBX_UNUSED uint64_t nbx_trunc_usize(int64_t v) { return (uint64_t)(size_t)v; }
static inline NBX_UNUSED int64_t nbx_trunc_bool(int64_t v) { return v != 0 ? 1 : 0; }
static inline NBX_UNUSED int64_t nbx_trunc_char(int64_t v) { return (int64_t)(uint32_t)v; }
static inline NBX_UNUSED double nbx_trunc_f32(double v) { return (double)(float)v; }
static inline NBX_UNUSED NbVal nb_uint64(uint64_t u) {
    NbVal v;
    v.tag = NB_TAG_INT;
    v.u.u = u;
    return v;
}
static inline NBX_UNUSED NbVal nb_i8(int64_t i) { return nb_int((int64_t)(int8_t)i); }
static inline NBX_UNUSED NbVal nb_i16(int64_t i) { return nb_int((int64_t)(int16_t)i); }
static inline NBX_UNUSED NbVal nb_i32(int64_t i) { return nb_int((int64_t)(int32_t)i); }
static inline NBX_UNUSED NbVal nb_i64(int64_t i) { return nb_int(i); }
static inline NBX_UNUSED NbVal nb_isize(int64_t i) { return nb_int((int64_t)(ptrdiff_t)i); }
static inline NBX_UNUSED NbVal nb_u8(int64_t i) { return nb_int((int64_t)(uint8_t)i); }
static inline NBX_UNUSED NbVal nb_u16(int64_t i) { return nb_int((int64_t)(uint16_t)i); }
static inline NBX_UNUSED NbVal nb_u32(int64_t i) { return nb_int((int64_t)(uint32_t)i); }
static inline NBX_UNUSED NbVal nb_u64(uint64_t u) { return nb_uint64(u); }
static inline NBX_UNUSED NbVal nb_usize(size_t u) { return nb_uint64((uint64_t)u); }
static inline NBX_UNUSED NbVal nb_bool(int64_t i) { return nb_int(i != 0 ? 1 : 0); }
static inline NBX_UNUSED NbVal nb_char(int64_t i) { return nb_int((int64_t)(uint32_t)i); }
static inline NBX_UNUSED NbVal nb_f32(double f) {
    NbVal v;
    v.tag = NB_TAG_FLOAT;
    v.u.f = (double)(float)f;
    return v;
}
static inline NBX_UNUSED NbVal nb_f64(double f) {
    NbVal v;
    v.tag = NB_TAG_FLOAT;
    v.u.f = f;
    return v;
}
static inline NBX_UNUSED NbVal nb_bin_new(NbVal n) {
    int64_t len;
    char *p;
    if (NBX_UNLIKELY(n.tag != NB_TAG_INT || n.u.i < 0))
        nb_panic_msg("bytes.new: invalid length");
    len = n.u.i;
    p = nb_bytes_alloc(len > 0 ? len : 1);
    if (len > 0) memset(p, 0, (size_t)len);
    return nb_str_take(p, len);
}
static inline NBX_UNUSED NbVal nb_bin_fill(NbVal n, NbVal val) {
    int64_t len;
    char *p;
    if (NBX_UNLIKELY(n.tag != NB_TAG_INT || n.u.i < 0))
        nb_panic_msg("bytes.fill: invalid length");
    if (NBX_UNLIKELY(val.tag != NB_TAG_INT))
        nb_panic_msg("bytes.fill: invalid byte");
    len = n.u.i;
    p = nb_bytes_alloc(len > 0 ? len : 1);
    if (len > 0) memset(p, (int)(val.u.i & 0xff), (size_t)len);
    return nb_str_take(p, len);
}
static inline NBX_UNUSED NbVal nb_bin_len(NbVal b) {
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR))
        nb_panic_msg("bytes.len: want bytes");
    return nb_int(((NbStr *)b.u.p)->len);
}
static inline NBX_UNUSED NbVal nb_bin_get(NbVal b, NbVal idx) {
    NbStr *s;
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR || idx.tag != NB_TAG_INT))
        nb_panic_msg("bytes.get: invalid args");
    s = (NbStr *)b.u.p;
    if (NBX_UNLIKELY(idx.u.i < 0 || idx.u.i >= s->len))
        nb_panic_fmt("bytes.get: index out of range: %lld", (long long)idx.u.i);
    return nb_int((int64_t)(unsigned char)s->bytes[idx.u.i]);
}
static inline NBX_UNUSED void nb_bin_set(NbVal b, NbVal idx, NbVal val) {
    NbStr *s;
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR || idx.tag != NB_TAG_INT || val.tag != NB_TAG_INT))
        nb_panic_msg("bytes.set: invalid args");
    s = (NbStr *)b.u.p;
    if (NBX_UNLIKELY(idx.u.i < 0 || idx.u.i >= s->len))
        nb_panic_fmt("bytes.set: index out of range: %lld", (long long)idx.u.i);
    s->bytes[idx.u.i] = (char)(unsigned char)(val.u.i & 0xff);
}
static inline NBX_UNUSED NbVal nb_bin_slice(NbVal b, NbVal start, NbVal end) {
    NbStr *s;
    int64_t a, e, n;
    char *p;
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR || start.tag != NB_TAG_INT || end.tag != NB_TAG_INT))
        nb_panic_msg("bytes.slice: invalid args");
    s = (NbStr *)b.u.p;
    a = start.u.i;
    e = end.u.i;
    if (a < 0) a = 0;
    if (e > s->len) e = s->len;
    if (e < a) e = a;
    n = e - a;
    p = nb_bytes_alloc(n > 0 ? n : 1);
    if (n > 0) memcpy(p, s->bytes + a, (size_t)n);
    return nb_str_take(p, n);
}
static inline NBX_UNUSED NbVal nb_bin_concat(NbVal a, NbVal b) {
    NbStr *sa, *sb;
    int64_t n;
    char *p;
    if (NBX_UNLIKELY(a.tag != NB_TAG_STR || b.tag != NB_TAG_STR))
        nb_panic_msg("bytes.concat: invalid args");
    sa = (NbStr *)a.u.p;
    sb = (NbStr *)b.u.p;
    n = sa->len + sb->len;
    p = nb_bytes_alloc(n > 0 ? n : 1);
    if (sa->len > 0) memcpy(p, sa->bytes, (size_t)sa->len);
    if (sb->len > 0) memcpy(p + sa->len, sb->bytes, (size_t)sb->len);
    return nb_str_take(p, n);
}
static inline NBX_UNUSED uint64_t nbx_bin_ru(NbVal b, NbVal off, int width, int be) {
    NbStr *s;
    int64_t o, i;
    uint64_t acc = 0;
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR || off.tag != NB_TAG_INT))
        nb_panic_msg("bytes.read: invalid args");
    s = (NbStr *)b.u.p;
    o = off.u.i;
    if (NBX_UNLIKELY(o < 0 || o + width > s->len))
        nb_panic_fmt("bytes.read: out of range at %lld", (long long)o);
    if (be) {
        for (i = 0; i < width; i++)
            acc = (acc << 8) | (uint64_t)(unsigned char)s->bytes[o + i];
    } else {
        for (i = width - 1; i >= 0; i--)
            acc = (acc << 8) | (uint64_t)(unsigned char)s->bytes[o + i];
    }
    return acc;
}
static inline NBX_UNUSED void nbx_bin_wu(NbVal b, NbVal off, uint64_t v, int width, int be) {
    NbStr *s;
    int64_t o, i;
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR || off.tag != NB_TAG_INT))
        nb_panic_msg("bytes.write: invalid args");
    s = (NbStr *)b.u.p;
    o = off.u.i;
    if (NBX_UNLIKELY(o < 0 || o + width > s->len))
        nb_panic_fmt("bytes.write: out of range at %lld", (long long)o);
    if (be) {
        for (i = width - 1; i >= 0; i--) {
            s->bytes[o + i] = (char)(unsigned char)(v & 0xffU);
            v >>= 8;
        }
    } else {
        for (i = 0; i < width; i++) {
            s->bytes[o + i] = (char)(unsigned char)(v & 0xffU);
            v >>= 8;
        }
    }
}
static inline NBX_UNUSED NbVal nb_bin_ru16_le(NbVal b, NbVal o) { return nb_int((int64_t)nbx_bin_ru(b, o, 2, 0)); }
static inline NBX_UNUSED NbVal nb_bin_ru16_be(NbVal b, NbVal o) { return nb_int((int64_t)nbx_bin_ru(b, o, 2, 1)); }
static inline NBX_UNUSED NbVal nb_bin_ru32_le(NbVal b, NbVal o) { return nb_int((int64_t)nbx_bin_ru(b, o, 4, 0)); }
static inline NBX_UNUSED NbVal nb_bin_ru32_be(NbVal b, NbVal o) { return nb_int((int64_t)nbx_bin_ru(b, o, 4, 1)); }
static inline NBX_UNUSED NbVal nb_bin_ru64_le(NbVal b, NbVal o) { return nb_uint64(nbx_bin_ru(b, o, 8, 0)); }
static inline NBX_UNUSED NbVal nb_bin_ru64_be(NbVal b, NbVal o) { return nb_uint64(nbx_bin_ru(b, o, 8, 1)); }
static inline NBX_UNUSED NbVal nb_bin_rf32_le(NbVal b, NbVal o) {
    uint32_t bits = (uint32_t)nbx_bin_ru(b, o, 4, 0);
    float fv;
    memcpy(&fv, &bits, 4);
    return nb_f64((double)fv);
}
static inline NBX_UNUSED NbVal nb_bin_rf64_le(NbVal b, NbVal o) {
    uint64_t bits = nbx_bin_ru(b, o, 8, 0);
    double dv;
    memcpy(&dv, &bits, 8);
    return nb_f64(dv);
}
static inline NBX_UNUSED void nb_bin_wu16_le(NbVal b, NbVal o, NbVal v) { nbx_bin_wu(b, o, (uint64_t)v.u.i, 2, 0); }
static inline NBX_UNUSED void nb_bin_wu16_be(NbVal b, NbVal o, NbVal v) { nbx_bin_wu(b, o, (uint64_t)v.u.i, 2, 1); }
static inline NBX_UNUSED void nb_bin_wu32_le(NbVal b, NbVal o, NbVal v) { nbx_bin_wu(b, o, (uint64_t)v.u.i, 4, 0); }
static inline NBX_UNUSED void nb_bin_wu32_be(NbVal b, NbVal o, NbVal v) { nbx_bin_wu(b, o, (uint64_t)v.u.i, 4, 1); }
static inline NBX_UNUSED void nb_bin_wu64_le(NbVal b, NbVal o, NbVal v) { nbx_bin_wu(b, o, v.u.u, 8, 0); }
static inline NBX_UNUSED void nb_bin_wu64_be(NbVal b, NbVal o, NbVal v) { nbx_bin_wu(b, o, v.u.u, 8, 1); }
static inline NBX_UNUSED void nb_bin_wf32_le(NbVal b, NbVal o, NbVal v) {
    float fv = (float)v.u.f;
    uint32_t bits;
    memcpy(&bits, &fv, 4);
    nbx_bin_wu(b, o, (uint64_t)bits, 4, 0);
}
static inline NBX_UNUSED void nb_bin_wf64_le(NbVal b, NbVal o, NbVal v) {
    double dv = v.u.f;
    uint64_t bits;
    memcpy(&bits, &dv, 8);
    nbx_bin_wu(b, o, bits, 8, 0);
}
static inline NBX_UNUSED NbVal nb_bin_to_hex(NbVal b) {
    static const char hx[] = "0123456789abcdef";
    NbStr *s;
    int64_t i;
    char *p;
    if (NBX_UNLIKELY(b.tag != NB_TAG_STR))
        nb_panic_msg("bytes.to_hex: want bytes");
    s = (NbStr *)b.u.p;
    p = nb_bytes_alloc(s->len * 2 > 0 ? s->len * 2 : 1);
    for (i = 0; i < s->len; i++) {
        unsigned char c = (unsigned char)s->bytes[i];
        p[i * 2] = hx[c >> 4];
        p[i * 2 + 1] = hx[c & 0x0f];
    }
    return nb_str_take(p, s->len * 2);
}
static inline NBX_UNUSED int nbx_hex_dig(unsigned char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}
static inline NBX_UNUSED NbVal nb_bin_from_hex(NbVal h) {
    NbStr *s;
    int64_t n, i;
    char *p;
    if (NBX_UNLIKELY(h.tag != NB_TAG_STR))
        nb_panic_msg("bytes.from_hex: want str");
    s = (NbStr *)h.u.p;
    if (NBX_UNLIKELY((s->len & 1) != 0))
        nb_panic_msg("bytes.from_hex: odd hex length");
    n = s->len / 2;
    p = nb_bytes_alloc(n > 0 ? n : 1);
    for (i = 0; i < n; i++) {
        int hi = nbx_hex_dig((unsigned char)s->bytes[i * 2]);
        int lo = nbx_hex_dig((unsigned char)s->bytes[i * 2 + 1]);
        if (NBX_UNLIKELY(hi < 0 || lo < 0))
            nb_panic_msg("bytes.from_hex: invalid hex digit");
        p[i] = (char)(unsigned char)((hi << 4) | lo);
    }
    return nb_str_take(p, n);
}
void nbx_gc_wb_slow(void *owner);
static inline void nbx_gc_wb(void *owner, NbVal v) {
    if (v.tag == NB_TAG_STR || v.tag == NB_TAG_ARR || v.tag == NB_TAG_REC ||
        v.tag == NB_TAG_FUNCTION || v.tag == NB_TAG_HANDLE) {
        nbx_gc_wb_slow(owner);
    }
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
                        nbx_gc_wb(blkv.u.p, x);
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
    nbx_gc_wb(a, x);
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
    nbx_gc_wb(a, x);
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
        nbx_gc_wb(r, v);
        return;
    }
    i = nbx_field_slot(r, key, klen);
    *cache = i;
    r->vals[i] = v;
    nbx_gc_wb(r, v);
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
    nbx_gc_wb(rec.u.p, v);
}

NBX_LEAF void nbx_arr_put_u(NbVal arr, int64_t k, NbVal v) {
    ((NbArr *)arr.u.p)->items[k] = v;
    nbx_gc_wb(arr.u.p, v);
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
    nbx_gc_wb(r, v);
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
    nbx_gc_wb(r, v);
}

static inline NBX_UNUSED void nb_wire_push(NbVal w, NbVal x) {
    NbVal bufv = nb_field(w, "buf", 3);
    NbVal headv = nb_field(w, "head", 4);
    NbVal lenv = nb_field(w, "len", 3);
    if (NBX_UNLIKELY(bufv.tag != NB_TAG_ARR || headv.tag != NB_TAG_INT || lenv.tag != NB_TAG_INT))
        nb_panic_msg("wire.push: invalid wire state");
    NbArr *buf = (NbArr *)bufv.u.p;
    int64_t cap = buf->len;
    int64_t head = headv.u.i;
    int64_t len = lenv.u.i;
    if (NBX_UNLIKELY(len >= cap)) {
        int64_t ncap = cap < 8 ? 8 : cap * 2;
        NbVal nbufv = nb_filled(nb_int(ncap), nb_null());
        NbArr *nbuf = (NbArr *)nbufv.u.p;
        int64_t i;
        for (i = 0; i < len; i++) {
            int64_t idx = head + i;
            if (idx >= cap) idx -= cap;
            nbuf->items[i] = buf->items[idx];
        }
        nbx_gc_wb(nbuf, nbuf->items[0]);
        nb_set_field(w, "buf", 3, nbufv);
        nb_set_field(w, "head", 4, nb_int(0));
        buf = nbuf;
        cap = ncap;
        head = 0;
    }
    int64_t tail = head + len;
    if (tail >= cap) tail -= cap;
    buf->items[tail] = x;
    nbx_gc_wb(buf, x);
    nb_set_field(w, "len", 3, nb_int(len + 1));
}

static inline NBX_UNUSED NbVal nb_wire_pop(NbVal w) {
    NbVal bufv = nb_field(w, "buf", 3);
    NbVal headv = nb_field(w, "head", 4);
    NbVal lenv = nb_field(w, "len", 3);
    if (NBX_UNLIKELY(bufv.tag != NB_TAG_ARR || headv.tag != NB_TAG_INT || lenv.tag != NB_TAG_INT))
        nb_panic_msg("wire.next: invalid wire state");
    int64_t len = lenv.u.i;
    if (NBX_UNLIKELY(len <= 0)) nb_panic_msg("wire: pop from empty");
    NbArr *buf = (NbArr *)bufv.u.p;
    int64_t cap = buf->len;
    int64_t head = headv.u.i;
    NbVal val = buf->items[head];
    buf->items[head] = nb_null();
    int64_t nhead = head + 1;
    if (nhead >= cap) nhead = 0;
    nb_set_field(w, "head", 4, nb_int(nhead));
    nb_set_field(w, "len", 3, nb_int(len - 1));
    return val;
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
    nbx_gc_wb(s, v);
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
    nbx_gc_wb(s, v);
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
