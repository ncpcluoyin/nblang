/* runtime/nbrt_abi.c — 面向汇编后端（stage2/nbir.mud）的统一指针 C ABI 桥接层
 *
 * 所有 NbVal 参数与返回值均通过指针（NbVal * / const NbVal *）传递，
 * 避免 Win64（>8B 结构体走 sret + 栈副本指针）与 SysV64（双寄存器）之间的
 * 结构体传参差异，同时将 nbrt.h 中的 static inline / NBX_LEAF 函数导出为
 * 真实可链接符号。
 */

#include "nbrt.h"

/* ── 1. 常量构造、拆箱与类型转换 ─────────────────────────────────────── */

void nb_abi_int(NbVal *out, int64_t v) { *out = nb_int(v); }
void nb_abi_uint64(NbVal *out, uint64_t v) { *out = nb_uint64(v); }
void nb_abi_float(NbVal *out, double v) { *out = nb_float(v); }
void nb_abi_null(NbVal *out) { *out = nb_null(); }
void nb_abi_str(NbVal *out, const char *bytes, int64_t len) { *out = nb_str(bytes, len); }
void nb_abi_str_ref(NbVal *out, NbStr *s) { *out = nb_str_ref(s); }

int64_t nb_abi_unbox_i(const NbVal *v) {
    nbx_want_int(*v, "unbox_i");
    return v->u.i;
}

double nb_abi_unbox_f(const NbVal *v) {
    if (NBX_UNLIKELY(v->tag != NB_TAG_FLOAT)) nbx_want_tag(*v, "float", "unbox_f");
    return v->u.f;
}

int64_t nb_abi_truthy(const NbVal *v) {
    nbx_want_int(*v, "cond");
    return v->u.i != 0 ? 1 : 0;
}

void nb_abi_to_int(NbVal *out, const NbVal *v) { *out = nb_to_int(*v); }
void nb_abi_to_float(NbVal *out, const NbVal *v) { *out = nb_to_float(*v); }

static int64_t nbx_abi_as_i64(const NbVal *v) {
    if (v->tag == NB_TAG_INT) return v->u.i;
    if (v->tag == NB_TAG_FLOAT) return nb_to_int(*v).u.i;
    nbx_want_int(*v, "cast");
    return 0;
}

static double nbx_abi_as_f64(const NbVal *v) {
    if (v->tag == NB_TAG_FLOAT) return v->u.f;
    if (v->tag == NB_TAG_INT) return (double)v->u.i;
    nbx_want_tag(*v, "float", "cast");
    return 0.0;
}

void nb_abi_cast_i8(NbVal *out, const NbVal *v) { *out = nb_i8(nbx_abi_as_i64(v)); }
void nb_abi_cast_i16(NbVal *out, const NbVal *v) { *out = nb_i16(nbx_abi_as_i64(v)); }
void nb_abi_cast_i32(NbVal *out, const NbVal *v) { *out = nb_i32(nbx_abi_as_i64(v)); }
void nb_abi_cast_i64(NbVal *out, const NbVal *v) { *out = nb_i64(nbx_abi_as_i64(v)); }
void nb_abi_cast_isize(NbVal *out, const NbVal *v) { *out = nb_isize(nbx_abi_as_i64(v)); }
void nb_abi_cast_u8(NbVal *out, const NbVal *v) { *out = nb_u8(nbx_abi_as_i64(v)); }
void nb_abi_cast_u16(NbVal *out, const NbVal *v) { *out = nb_u16(nbx_abi_as_i64(v)); }
void nb_abi_cast_u32(NbVal *out, const NbVal *v) { *out = nb_u32(nbx_abi_as_i64(v)); }
void nb_abi_cast_u64(NbVal *out, const NbVal *v) { *out = nb_u64((uint64_t)nbx_abi_as_i64(v)); }
void nb_abi_cast_usize(NbVal *out, const NbVal *v) { *out = nb_usize((size_t)nbx_abi_as_i64(v)); }
void nb_abi_cast_bool(NbVal *out, const NbVal *v) { *out = nb_bool(nbx_abi_as_i64(v)); }
void nb_abi_cast_char(NbVal *out, const NbVal *v) { *out = nb_char(nbx_abi_as_i64(v)); }
void nb_abi_cast_f32(NbVal *out, const NbVal *v) { *out = nb_f32(nbx_abi_as_f64(v)); }
void nb_abi_cast_f64(NbVal *out, const NbVal *v) { *out = nb_f64(nbx_abi_as_f64(v)); }

/* ── 2. 算术、位运算与比较 ───────────────────────────────────────────── */

void nb_abi_add(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_add(*a, *b); }
void nb_abi_sub(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_sub(*a, *b); }
void nb_abi_mul(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_mul(*a, *b); }
void nb_abi_div(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_div(*a, *b); }
void nb_abi_mod(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_mod(*a, *b); }
void nb_abi_and(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_and(*a, *b); }
void nb_abi_or(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_or(*a, *b); }
void nb_abi_xor(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_xor(*a, *b); }
void nb_abi_shl(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_shl(*a, *b); }
void nb_abi_shr(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_shr(*a, *b); }
void nb_abi_neg(NbVal *out, const NbVal *a) { *out = nb_negate(*a); }
void nb_abi_bitnot(NbVal *out, const NbVal *a) { *out = nb_not_bits(*a); }
void nb_abi_not(NbVal *out, const NbVal *a) { *out = nb_not(*a); }

void nb_abi_eq(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_eq(*a, *b); }
void nb_abi_ne(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_ne(*a, *b); }
void nb_abi_lt(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_lt(*a, *b); }
void nb_abi_le(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_le(*a, *b); }
void nb_abi_gt(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_gt(*a, *b); }
void nb_abi_ge(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_ge(*a, *b); }
void nb_abi_is(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_is(*a, *b); }
void nb_abi_not_is(NbVal *out, const NbVal *a, const NbVal *b) {
    NbVal r = nb_is(*a, *b);
    *out = nb_int(r.u.i == 0 ? 1 : 0);
}
void nb_abi_in(NbVal *out, const NbVal *a, const NbVal *b) { *out = nb_in(*a, *b); }
void nb_abi_not_in(NbVal *out, const NbVal *a, const NbVal *b) {
    NbVal r = nb_in(*a, *b);
    *out = nb_int(r.u.i == 0 ? 1 : 0);
}

/* ── 3. 作用域、闭包与调用 ───────────────────────────────────────────── */

NScope *nb_abi_scope_new(NScope *parent, int64_t n) {
    return nb_scope_new(parent, n, NULL, NULL);
}

void nb_abi_slot_get(NbVal *out, NScope *s, int64_t depth, int64_t idx) {
    *out = nb_slot_get(s, depth, idx);
}

void nb_abi_slot_set(NScope *s, int64_t depth, int64_t idx, const NbVal *v) {
    nb_slot_set(s, depth, idx, *v);
}

void nb_abi_arity(int64_t got, int64_t want) {
    nb_arity(got, want);
}

void nb_abi_closure(NbVal *out, void *code, NScope *env, int64_t arity) {
    *out = nb_closure_new(code, env, arity);
}

void nb_abi_call(NbVal *out, const NbVal *callee, NbVal *argv, int64_t argc) {
    *out = nb_call(*callee, argv, argc);
}

/* ── 4. 记录、数组、Vec、Wire、迭代与 Option ─────────────────────────── */

void nb_abi_rec_new(NbVal *out, int64_t n) { *out = nb_rec_new(n); }
void nb_abi_rec_key(const NbVal *rec, int64_t idx, const char *key, int64_t klen) {
    nb_rec_key(*rec, idx, key, klen);
}
void nb_abi_rec_put(const NbVal *rec, int64_t idx, const NbVal *v) {
    nb_rec_put(*rec, idx, *v);
}
void nb_abi_rec_at(NbVal *out, const NbVal *rec, int64_t idx) {
    if (NBX_UNLIKELY(rec->tag != NB_TAG_REC)) nb_panic_msg("rec_at: want rec");
    *out = ((NbRec *)rec->u.p)->vals[idx];
}
void nb_abi_field(NbVal *out, const NbVal *rec, const char *key, int64_t klen) {
    *out = nb_field(*rec, key, klen);
}
void nb_abi_set_field(const NbVal *rec, const char *key, int64_t klen, const NbVal *v) {
    nb_set_field(*rec, key, klen, *v);
}

void nb_abi_arr_new(NbVal *out, int64_t n) { *out = nb_arr_new(n); }
void nb_abi_arr_put(const NbVal *arr, int64_t idx, const NbVal *v) {
    nb_arr_put(*arr, idx, *v);
}
void nb_abi_at(NbVal *out, const NbVal *v, const NbVal *idx) { *out = nb_at(*v, *idx); }
void nb_abi_set_at(const NbVal *v, const NbVal *idx, const NbVal *x) {
    nb_set_at(*v, *idx, *x);
}
void nb_abi_len(NbVal *out, const NbVal *v) { *out = nb_len(*v); }

void nb_abi_vec_push(const NbVal *v, const NbVal *x) { nb_vec_push(*v, *x); }
void nb_abi_wire_push(const NbVal *w, const NbVal *x) { nb_wire_push(*w, *x); }
void nb_abi_wire_pop(NbVal *out, const NbVal *w) { *out = nb_wire_pop(*w); }
int64_t nb_abi_wire_len(const NbVal *w) {
    NbVal lv = nb_field(*w, "len", 3);
    return lv.u.i;
}

void nb_abi_iter_len(NbVal *out, const NbVal *v) { *out = nb_iter_len(*v); }
void nb_abi_iter_at(NbVal *out, const NbVal *v, const NbVal *idx) {
    *out = nb_iter_at(*v, *idx);
}

int64_t nb_abi_opt_has(const NbVal *opt) {
    NbVal hv = nb_field(*opt, "has", 3);
    nbx_want_int(hv, "opt_has");
    return hv.u.i != 0 ? 1 : 0;
}

void nb_abi_opt_val(NbVal *out, const NbVal *opt) {
    *out = nb_field(*opt, "value", 5);
}
