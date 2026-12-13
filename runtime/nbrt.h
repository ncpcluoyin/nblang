#include <stdint.h>
#include <stddef.h>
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

typedef struct {
    char *key;
    int64_t klen;
    NbVal v;
} NbField;

typedef struct {
    int64_t n;
    NbField *f;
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
    uint8_t *frozen;
};

extern NbHere nb_here;
extern const char *const nb_file_names[];
extern const int64_t nb_file_count;

NbVal nb_int(int64_t i);
NbVal nb_float(double f);
NbVal nb_str(const char *bytes, int64_t len);
NbVal nb_null(void);

NbVal nb_add(NbVal a, NbVal b);
NbVal nb_sub(NbVal a, NbVal b);
NbVal nb_mul(NbVal a, NbVal b);
NbVal nb_div(NbVal a, NbVal b);
NbVal nb_mod(NbVal a, NbVal b);
NbVal nb_negate(NbVal a);
NbVal nb_and(NbVal a, NbVal b);
NbVal nb_or(NbVal a, NbVal b);
NbVal nb_xor(NbVal a, NbVal b);
NbVal nb_not_bits(NbVal a);
NbVal nb_shl(NbVal a, NbVal b);
NbVal nb_shr(NbVal a, NbVal b);
NbVal nb_not(NbVal a);
int64_t nb_truth(NbVal a);
NbVal nb_lt(NbVal a, NbVal b);
NbVal nb_le(NbVal a, NbVal b);
NbVal nb_gt(NbVal a, NbVal b);
NbVal nb_ge(NbVal a, NbVal b);
NbVal nb_eq(NbVal a, NbVal b);
NbVal nb_ne(NbVal a, NbVal b);
NbVal nb_is(NbVal a, NbVal b);
NbVal nb_in(NbVal a, NbVal b);

NScope *nb_scope_new(NScope *parent, int64_t n);
void nb_slot_def(NScope *s, int64_t idx, const char *name, int64_t frozen);
NbVal nb_slot_get(NScope *s, int64_t depth, int64_t idx);
void nb_slot_set(NScope *s, int64_t depth, int64_t idx, NbVal v);

NbVal nb_closure_new(void *code, NScope *env, int64_t arity);
NbVal nb_call(NbVal f, NbVal *argv, int64_t argc);
void nb_arity(int64_t got, int64_t want);

NbVal nb_rec_new(int64_t n);
void nb_rec_key(NbVal rec, int64_t idx, const char *key, int64_t klen);
void nb_rec_put(NbVal rec, int64_t idx, NbVal v);
NbVal nb_arr_new(int64_t n);
void nb_arr_put(NbVal arr, int64_t idx, NbVal v);
NbVal nb_arr_grow(NbVal arr, int64_t n);
NbVal nb_at(NbVal v, NbVal idx);
void nb_set_at(NbVal v, NbVal idx, NbVal x);
NbVal nb_field(NbVal rec, const char *key, int64_t klen);
void nb_set_field(NbVal rec, const char *key, int64_t klen, NbVal v);
NbVal nb_has_field(NbVal rec, const char *key, int64_t klen);
NbVal nb_keys(NbVal rec);

NbVal nb_iter_len(NbVal v);
NbVal nb_iter_at(NbVal v, NbVal idx);

int64_t nb_match_int(NbVal v, int64_t lit);
int64_t nb_match_float(NbVal v, double lit);
int64_t nb_match_str(NbVal v, const char *bytes, int64_t len);
int64_t nb_match_null(NbVal v);

void nb_panic_msg(const char *msg);
void nb_panic_fmt(const char *fmt, ...);
void nb_set_here(int64_t file, int64_t line, int64_t col);
void nb_startup(int argc, char **argv);

int64_t nb_arg_int(NbVal v, const char *who);
double nb_arg_float(NbVal v, const char *who);
const char *nb_arg_str(NbVal v, const char *who, size_t *len);
NbHandle *nb_arg_handle(NbVal v, const char *who);
NbVal nb_handle_or_null(void *p);
NbVal nb_handle_require(void *p, const char *who);
NbVal nb_handle_from(void *p);
void *nb_arena_zero(int64_t n);
NbVal nb_scalar_int(int64_t v);
NbVal nb_scalar_float(double v);
NbVal nb_scalar_str(const char *s);
char *nb_bytes_alloc(int64_t cap);
NbVal nb_str_take(char *bytes, int64_t len);
void nb_panic_arity(int64_t want, int64_t got);
void nb_panic_status(const char *who, int64_t code);

NbVal nb_filled(int64_t n, NbVal v);
NbVal nb_len(NbVal v);
NbVal nb_slice(NbVal v, NbVal from, NbVal to);
NbVal nb_join(NbVal arr, const char *sep, int64_t seplen);
NbVal nb_character(int64_t n);
NbVal nb_parse_float(const char *s, int64_t len);
NbVal nb_to_string_float(double f);
NbVal nb_to_float(NbVal v);
NbVal nb_to_int(NbVal v);
NbVal nb_file_exists(const char *p, int64_t len);
NbVal nb_read_fd(int64_t fd, int64_t max);
void nb_write_fd(int64_t fd, const char *p, int64_t len);
int64_t nb_open(const char *p, int64_t len, int64_t flags, int64_t mode);
void nb_close(int64_t fd);
NbVal nb_isatty(int64_t fd);
NbVal nb_environment(const char *p, int64_t len);
NbVal nb_arguments(void);
void nb_exit(int64_t code);
void nb_panic(const char *p, int64_t len);
NbVal nb_type_of(NbVal v);
