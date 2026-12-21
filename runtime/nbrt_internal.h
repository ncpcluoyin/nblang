/* ==================================================================
 * nbrt_internal.h - runtime 各编译单元之间的私有接口
 * ==================================================================
 *
 * **不嵌入生成的 C**（09 §8 嵌入的是 nbrt.h）。这里只放五个 .c 之间共享
 * 的辅助函数声明：arena、panic 出口依赖的平台薄层、以及原语实参/返回值
 * 的转换工具。
 *
 * 命名约定：全部 nbx_ 前缀（x = internal）。它们不是 09 §11 的私有契约，
 * 随时可以拆并；改这里不需要动生成代码。
 * ================================================================== */

#ifndef NBRT_INTERNAL_H
#define NBRT_INTERNAL_H

#include "nbrt.h"

#include <stddef.h>

/* 平台薄层（nbrt_core.c）：返回 -1/0 表示失败，调用方转成 panic。 */
int nbx_os_write_all(int64_t fd, const char *p, size_t n);
int64_t nbx_os_read(int64_t fd, char *p, size_t n);
int nbx_os_isatty(int64_t fd);
int nbx_os_exists(const char *path);
int64_t nbx_os_open(const char *path, int64_t flags, int64_t mode);
int nbx_os_close(int64_t fd);

/* arena（nbrt_core.c）：1MB 块、16 字节对齐、只增不减；OOM 直接 _Exit(2)。 */
#define NBX_BLOCK_SIZE ((size_t)1048576)
#define NBX_ALIGN ((size_t)16)
typedef struct NbxBlock {
    struct NbxBlock *next;
    size_t used;
    size_t cap;
    unsigned char *mem;
} NbxBlock;
extern NbxBlock *nbx_blocks;
void *nbx_arena_bump_slow(size_t n);
void *nbx_arena_alloc(size_t n);
void nbx_oom(void);
NBX_LEAF void *nbx_arena_bump(size_t n) {
    NbxBlock *b;
    if (NBX_UNLIKELY(n > SIZE_MAX - NBX_ALIGN)) nbx_oom();
    n = (n + (NBX_ALIGN - 1)) & ~(NBX_ALIGN - 1);
    if (n == 0) n = NBX_ALIGN;
    b = nbx_blocks;
    if (NBX_LIKELY(b != NULL && n <= b->cap - b->used)) {
        void *p = b->mem + b->used;
        b->used += n;
        return p;
    }
    return nbx_arena_bump_slow(n);
}

/* 值与原语辅助（nbrt_value.c）：拷贝、实参角色检查。 */
NbVal nbx_str_copy(const char *bytes, int64_t len);
char *nbx_cstr_copy(const char *p, int64_t len, const char *who);
NBX_LEAF int64_t nbx_int_arg(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_INT))
        nb_panic_fmt("%s: want int, got %s", who, nbx_tag_name(v.tag));
    return v.u.i;
}
NBX_LEAF double nbx_float_arg(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_FLOAT))
        nb_panic_fmt("%s: want float, got %s", who, nbx_tag_name(v.tag));
    return v.u.f;
}
NBX_LEAF NbStr *nbx_str_arg(NbVal v, const char *who) {
    if (NBX_UNLIKELY(v.tag != NB_TAG_STR))
        nb_panic_fmt("%s: want str, got %s", who, nbx_tag_name(v.tag));
    return (NbStr *)v.u.p;
}
char *nbx_cstr_arg(NbVal v, const char *who);
void nbx_want_tag(NbVal v, const char *want, const char *who);

/* 保存的命令行（nbrt_core.c 的 nb_startup 写，nbrt_io.c 的 nb_arguments 读）。 */
extern int nbx_argc;
extern char **nbx_argv;

/* GC（nbrt_gc.c）。 */
extern int nbx_gc_on;
extern void *nbx_stack_base;
enum {
    NBX_GC_BLOB = 0,
    NBX_GC_STR = 1,
    NBX_GC_ARR = 2,
    NBX_GC_REC = 3,
    NBX_GC_SCOPE = 4,
    NBX_GC_CLOSURE = 5,
    NBX_GC_HANDLE = 6,
    NBX_GC_SHAPE = 7
};
void *nbx_gc_alloc_kind(int kind, size_t n);
static inline void *nbx_arena_alloc_kind(int kind, size_t n) {
    if (NBX_UNLIKELY(nbx_gc_on)) return nbx_gc_alloc_kind(kind, n);
    return nbx_arena_bump(n);
}
static inline void *nbx_alloc_mul(int64_t count, size_t elem) {
    if (count < 0) nbx_oom();
    if (elem != 0 && (uint64_t)count > (uint64_t)(SIZE_MAX / elem)) nbx_oom();
    return nbx_arena_alloc_kind(NBX_GC_BLOB, (size_t)count * elem);
}
void *nbx_gc_alloc(size_t n);
void nbx_gc_init_env(void);
void nbx_gc_mark_word(uintptr_t w);
void nb_gc_add_root(NbVal *slot);
void nbx_gc_scan_arena(void (*visit)(uintptr_t));

#endif
