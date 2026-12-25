#include "nbrt_internal.h"

#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <malloc.h>
#endif

typedef struct NbxGcHdr {
    struct NbxGcHdr *next;
    size_t size;
    uint8_t mark;
    uint8_t kind;
    uint8_t flags;
} NbxGcHdr;

#define NBX_GC_FLAG_SLAB 1
#define NBX_GC_FLAG_LIVE 2
#define NBX_GC_FLAG_OLD  4
#define NBX_GC_FLAG_REM  8
#define NBX_GC_SLAB_BYTES ((size_t)64 * 1024)
#define NBX_GC_SLAB_MAX_OBJ 4096
#define NBX_GC_SLAB_CLASSES ((NBX_GC_SLAB_MAX_OBJ / 16) + 1)
#define NBX_GC_MINOR_LIMIT ((size_t)16 * 1024 * 1024)

typedef struct NbxGcSlab {
    struct NbxGcSlab *next;
    uintptr_t base;
    uintptr_t end;
    size_t used;
    size_t cap;
    size_t stride;
    uint64_t inv;
    int cls;
    uint8_t has_young;
} NbxGcSlab;

static NbxGcSlab *nbx_gc_slabs;
static NbxGcSlab *nbx_gc_slab_cur[NBX_GC_SLAB_CLASSES];
static NbxGcSlab **nbx_gc_page_tab;
static size_t nbx_gc_page_cap;
static size_t nbx_gc_page_count;

static void *nbx_aligned_slab_alloc(void) {
#ifdef _WIN32
    void *p = _aligned_malloc(NBX_GC_SLAB_BYTES, NBX_GC_SLAB_BYTES);
    if (p == NULL) nbx_oom();
    memset(p, 0, NBX_GC_SLAB_BYTES);
    return p;
#else
    void *p = NULL;
    if (posix_memalign(&p, NBX_GC_SLAB_BYTES, NBX_GC_SLAB_BYTES) != 0 || p == NULL) nbx_oom();
    memset(p, 0, NBX_GC_SLAB_BYTES);
    return p;
#endif
}

static void nbx_aligned_slab_free(void *p) {
#ifdef _WIN32
    _aligned_free(p);
#else
    free(p);
#endif
}

static size_t nbx_page_hash(uintptr_t page) {
    uintptr_t k = page >> 16;
    k ^= k >> 33;
    k *= (uintptr_t)0xff51afd7ed558ccdULL;
    k ^= k >> 33;
    return (size_t)k;
}

static void nbx_page_rehash(size_t new_cap) {
    NbxGcSlab **old = nbx_gc_page_tab;
    size_t old_cap = nbx_gc_page_cap;
    size_t i;
    NbxGcSlab **nt = (NbxGcSlab **)calloc(new_cap, sizeof(*nt));
    if (nt == NULL) nbx_oom();
    nbx_gc_page_tab = nt;
    nbx_gc_page_cap = new_cap;
    for (i = 0; i < old_cap; i++) {
        NbxGcSlab *s = old[i];
        if (s != NULL) {
            size_t p = nbx_page_hash((uintptr_t)s) & (new_cap - 1);
            while (nbx_gc_page_tab[p] != NULL) p = (p + 1) & (new_cap - 1);
            nbx_gc_page_tab[p] = s;
        }
    }
    free(old);
}

static void nbx_page_insert(NbxGcSlab *s) {
    size_t mask, p;
    if (nbx_gc_page_cap == 0) {
        nbx_gc_page_tab = (NbxGcSlab **)calloc(512, sizeof(*nbx_gc_page_tab));
        if (nbx_gc_page_tab == NULL) nbx_oom();
        nbx_gc_page_cap = 512;
    } else if ((nbx_gc_page_count + 1) * 2 >= nbx_gc_page_cap) {
        nbx_page_rehash(nbx_gc_page_cap * 2);
    }
    mask = nbx_gc_page_cap - 1;
    p = nbx_page_hash((uintptr_t)s) & mask;
    while (nbx_gc_page_tab[p] != NULL) p = (p + 1) & mask;
    nbx_gc_page_tab[p] = s;
    nbx_gc_page_count++;
}

static void nbx_page_remove(NbxGcSlab *s) {
    size_t mask, i, j, k;
    if (nbx_gc_page_cap == 0) return;
    mask = nbx_gc_page_cap - 1;
    i = nbx_page_hash((uintptr_t)s) & mask;
    while (nbx_gc_page_tab[i] != NULL && nbx_gc_page_tab[i] != s)
        i = (i + 1) & mask;
    if (nbx_gc_page_tab[i] == NULL) return;
    j = i;
    k = (i + 1) & mask;
    while (nbx_gc_page_tab[k] != NULL) {
        size_t home = nbx_page_hash((uintptr_t)nbx_gc_page_tab[k]) & mask;
        if (((j - home) & mask) < ((k - home) & mask)) {
            nbx_gc_page_tab[j] = nbx_gc_page_tab[k];
            j = k;
        }
        k = (k + 1) & mask;
    }
    nbx_gc_page_tab[j] = NULL;
    if (nbx_gc_page_count > 0) nbx_gc_page_count--;
}

static NbxGcHdr *nbx_gc_slab_alloc(int cls, size_t n) {
    size_t stride = sizeof(NbxGcHdr) + n;
    NbxGcSlab *s = nbx_gc_slab_cur[cls];
    if (s == NULL || s->cap - s->used < stride) {
        size_t hdr_sz = (sizeof(NbxGcSlab) + 15) & ~(size_t)15;
        size_t cap = NBX_GC_SLAB_BYTES - hdr_sz;
        s = (NbxGcSlab *)nbx_aligned_slab_alloc();
        s->next = nbx_gc_slabs;
        s->base = (uintptr_t)s + hdr_sz;
        s->end = (uintptr_t)s + NBX_GC_SLAB_BYTES;
        s->used = 0;
        s->cap = cap;
        s->stride = stride;
        s->inv = UINT64_C(0xFFFFFFFFFFFFFFFF) / (uint64_t)stride + 1;
        s->cls = cls;
        nbx_gc_slabs = s;
        nbx_gc_slab_cur[cls] = s;
        nbx_page_insert(s);
    }
    {
        NbxGcHdr *h = (NbxGcHdr *)(s->base + s->used);
        s->used += stride;
        h->flags = NBX_GC_FLAG_SLAB | NBX_GC_FLAG_LIVE;
        return h;
    }
}

#define NBX_GC_DEFAULT_LIMIT ((size_t)64 * 1024 * 1024)

int nbx_gc_on = 1;
void *nbx_stack_base;
static NbxGcHdr *nbx_gc_list;
static size_t nbx_gc_since;
static size_t nbx_gc_limit = NBX_GC_DEFAULT_LIMIT;
static int nbx_gc_limit_fixed;
static size_t nbx_gc_live;
static size_t nbx_gc_live_last;
static size_t nbx_gc_old_bytes;
static size_t nbx_gc_old_count;
static size_t nbx_gc_major_trig = NBX_GC_DEFAULT_LIMIT;
static NbxGcHdr **nbx_gc_rem;
static size_t nbx_gc_rem_n;
static size_t nbx_gc_rem_cap;
static int64_t nbx_gc_count;
static int nbx_gc_in_gc;
static int nbx_gc_stress;

static NbVal **nbx_gc_roots;
static int64_t nbx_gc_root_count;
static int64_t nbx_gc_root_cap;

static NbxGcHdr **nbx_gc_hash;
static size_t nbx_gc_hash_cap;
static size_t nbx_gc_hash_count;
static size_t nbx_gc_live_count;

#define NBX_GC_FREE_CLASSES 512
#define NBX_GC_FREE_MAX_BYTES ((size_t)16 * 1024 * 1024)
static NbxGcHdr *nbx_gc_free[NBX_GC_FREE_CLASSES];
static size_t nbx_gc_free_bytes;
static uintptr_t nbx_gc_lo = (uintptr_t)-1;
static uintptr_t nbx_gc_hi;

static int nbx_gc_free_class(size_t n) {
    size_t c = n / 16;
    if (c >= NBX_GC_FREE_CLASSES) return -1;
    return (int)c;
}

static NbxGcHdr **nbx_gc_stack;
static size_t nbx_gc_stack_n;
static size_t nbx_gc_stack_cap;

static void gc_push(NbxGcHdr *h) {
    if (h == NULL || h->mark || (h->flags & NBX_GC_FLAG_OLD)) return;
    h->mark = 1;
    if (nbx_gc_stack_n == nbx_gc_stack_cap) {
        size_t nc = nbx_gc_stack_cap ? nbx_gc_stack_cap * 2 : 1024;
        NbxGcHdr **ns = (NbxGcHdr **)realloc(nbx_gc_stack, nc * sizeof(*ns));
        if (ns == NULL) nbx_oom();
        nbx_gc_stack = ns;
        nbx_gc_stack_cap = nc;
    }
    nbx_gc_stack[nbx_gc_stack_n++] = h;
}

static void gc_push_rem_root(NbxGcHdr *h) {
    if (nbx_gc_stack_n == nbx_gc_stack_cap) {
        size_t nc = nbx_gc_stack_cap ? nbx_gc_stack_cap * 2 : 1024;
        NbxGcHdr **ns = (NbxGcHdr **)realloc(nbx_gc_stack, nc * sizeof(*ns));
        if (ns == NULL) nbx_oom();
        nbx_gc_stack = ns;
        nbx_gc_stack_cap = nc;
    }
    nbx_gc_stack[nbx_gc_stack_n++] = h;
}

static size_t gc_ptr_hash(uintptr_t key);

void nbx_gc_wb_slow(void *owner) {
    uintptr_t w = (uintptr_t)owner;
    NbxGcHdr *h = NULL;
    if (!nbx_gc_on || nbx_gc_old_count == 0 || w == 0) return;
    if (w < nbx_gc_lo || w >= nbx_gc_hi) return;
    if (nbx_gc_page_cap > 0) {
        uintptr_t page = w & ~(uintptr_t)(NBX_GC_SLAB_BYTES - 1);
        size_t pmask = nbx_gc_page_cap - 1;
        size_t pp = nbx_page_hash(page) & pmask;
        NbxGcSlab *s;
        while ((s = nbx_gc_page_tab[pp]) != NULL) {
            if ((uintptr_t)s == page) {
                if (w >= s->base + sizeof(NbxGcHdr) && w < s->end) {
                    h = (NbxGcHdr *)(w - sizeof(NbxGcHdr));
                }
                break;
            }
            pp = (pp + 1) & pmask;
        }
    }
    if (h == NULL && nbx_gc_hash_count > 0 && nbx_gc_hash_cap > 0) {
        size_t mask = nbx_gc_hash_cap - 1;
        size_t p = gc_ptr_hash(w) & mask;
        NbxGcHdr *cand;
        while ((cand = nbx_gc_hash[p]) != NULL) {
            if ((uintptr_t)(cand + 1) == w) {
                h = cand;
                break;
            }
            p = (p + 1) & mask;
        }
    }
    if (h != NULL && (h->flags & (NBX_GC_FLAG_OLD | NBX_GC_FLAG_REM)) == NBX_GC_FLAG_OLD) {
        h->flags |= NBX_GC_FLAG_REM;
        if (nbx_gc_rem_n == nbx_gc_rem_cap) {
            size_t nc = nbx_gc_rem_cap ? nbx_gc_rem_cap * 2 : 1024;
            NbxGcHdr **nr = (NbxGcHdr **)realloc(nbx_gc_rem, nc * sizeof(*nr));
            if (nr == NULL) nbx_oom();
            nbx_gc_rem = nr;
            nbx_gc_rem_cap = nc;
        }
        nbx_gc_rem[nbx_gc_rem_n++] = h;
    }
}

static size_t gc_ptr_hash(uintptr_t key) {
    key ^= key >> 33;
    key *= (uintptr_t)0xff51afd7ed558ccdULL;
    key ^= key >> 33;
    return (size_t)key;
}

static void gc_hash_rehash(size_t new_cap) {
    NbxGcHdr **old = nbx_gc_hash;
    size_t old_cap = nbx_gc_hash_cap;
    size_t i;
    NbxGcHdr **nh = (NbxGcHdr **)calloc(new_cap, sizeof(*nh));
    if (nh == NULL) nbx_oom();
    nbx_gc_hash = nh;
    nbx_gc_hash_cap = new_cap;
    for (i = 0; i < old_cap; i++) {
        NbxGcHdr *h = old[i];
        if (h != NULL) {
            size_t p = gc_ptr_hash((uintptr_t)(h + 1)) & (new_cap - 1);
            while (nbx_gc_hash[p] != NULL) p = (p + 1) & (new_cap - 1);
            nbx_gc_hash[p] = h;
        }
    }
    free(old);
}

static void gc_hash_insert(NbxGcHdr *h) {
    size_t cap = nbx_gc_hash_cap ? nbx_gc_hash_cap : 1024;
    size_t mask;
    size_t p;
    if (nbx_gc_hash_cap == 0) {
        nbx_gc_hash = (NbxGcHdr **)calloc(cap, sizeof(*nbx_gc_hash));
        if (nbx_gc_hash == NULL) nbx_oom();
        nbx_gc_hash_cap = cap;
    } else if ((nbx_gc_hash_count + 1) * 2 >= nbx_gc_hash_cap) {
        gc_hash_rehash(nbx_gc_hash_cap * 2);
    }
    mask = nbx_gc_hash_cap - 1;
    p = gc_ptr_hash((uintptr_t)(h + 1)) & mask;
    while (nbx_gc_hash[p] != NULL) p = (p + 1) & mask;
    nbx_gc_hash[p] = h;
}

static void gc_hash_remove(NbxGcHdr *h) {
    size_t mask;
    size_t i;
    size_t j;
    size_t k;
    if (nbx_gc_hash_cap == 0) return;
    mask = nbx_gc_hash_cap - 1;
    i = gc_ptr_hash((uintptr_t)(h + 1)) & mask;
    while (nbx_gc_hash[i] != NULL && nbx_gc_hash[i] != h)
        i = (i + 1) & mask;
    if (nbx_gc_hash[i] == NULL) return;
    j = i;
    k = (i + 1) & mask;
    while (nbx_gc_hash[k] != NULL) {
        size_t home = gc_ptr_hash((uintptr_t)(nbx_gc_hash[k] + 1)) & mask;
        if (((j - home) & mask) < ((k - home) & mask)) {
            nbx_gc_hash[j] = nbx_gc_hash[k];
            j = k;
        }
        k = (k + 1) & mask;
    }
    nbx_gc_hash[j] = NULL;
}


static void gc_mark_ptr(uintptr_t w) {
    NbxGcHdr *h;
    size_t mask;
    size_t p;
    if (w == 0 || nbx_gc_live_count == 0) return;
    if (w < nbx_gc_lo || w >= nbx_gc_hi) return;
    if (nbx_gc_page_cap > 0) {
        uintptr_t page = w & ~(uintptr_t)(NBX_GC_SLAB_BYTES - 1);
        size_t pmask = nbx_gc_page_cap - 1;
        size_t pp = nbx_page_hash(page) & pmask;
        NbxGcSlab *s;
        while ((s = nbx_gc_page_tab[pp]) != NULL) {
            if ((uintptr_t)s == page) {
                if (w >= s->base && w < s->end) {
                    size_t off = (size_t)(w - s->base);
                    if (off >= sizeof(NbxGcHdr)) {
                        uint64_t rem = (uint64_t)(off - sizeof(NbxGcHdr));
                        if (rem * s->inv < s->inv) {
                            h = (NbxGcHdr *)(w - sizeof(NbxGcHdr));
                            if (h->flags & NBX_GC_FLAG_LIVE) gc_push(h);
                        }
                    }
                }
                return;
            }
            pp = (pp + 1) & pmask;
        }
    }
    if (nbx_gc_hash_count == 0 || nbx_gc_hash_cap == 0) return;
    mask = nbx_gc_hash_cap - 1;
    p = gc_ptr_hash(w) & mask;
    while ((h = nbx_gc_hash[p]) != NULL) {
        if ((uintptr_t)(h + 1) == w) {
            gc_push(h);
            return;
        }
        p = (p + 1) & mask;
    }
}

void nbx_gc_mark_word(uintptr_t w) {
    gc_mark_ptr(w);
}

static void gc_scan_words(uintptr_t *p, uintptr_t *end) {
    while (p < end) {
        gc_mark_ptr((uintptr_t)*p);
        p++;
    }
}

static void gc_mark_val(NbVal v) {
    switch (v.tag) {
    case NB_TAG_STR:
    case NB_TAG_ARR:
    case NB_TAG_REC:
    case NB_TAG_FUNCTION:
    case NB_TAG_HANDLE:
        gc_mark_ptr((uintptr_t)v.u.p);
        break;
    default:
        break;
    }
}

static void gc_scan_stack(void) {
    jmp_buf jb;
    volatile char marker = 0;
    uintptr_t ma = (uintptr_t)&marker & ~(uintptr_t)(sizeof(uintptr_t) - 1);
    uintptr_t ba = (uintptr_t)nbx_stack_base & ~(uintptr_t)(sizeof(uintptr_t) - 1);
    uintptr_t *cur = (uintptr_t *)ma;
    uintptr_t *base = (uintptr_t *)ba;
    if (ma == 0 || ba == 0) return;
    if (cur <= base) {
        gc_scan_words(cur, (uintptr_t *)((char *)base + sizeof(uintptr_t)));
    } else {
        gc_scan_words(base, (uintptr_t *)((char *)cur + sizeof(uintptr_t)));
    }
    (void)setjmp(jb);
    gc_scan_words((uintptr_t *)&jb, (uintptr_t *)((char *)&jb + sizeof(jb)));
}

static void gc_scan_globals(void) {
    int64_t i = 0;
    while (i < nbx_gc_root_count) {
        NbVal *v = nbx_gc_roots[i];
        if (v != NULL) gc_mark_val(*v);
        i++;
    }
}

static size_t gc_env_limit(const char *s) {
    size_t n = 0;
    while (*s >= '0' && *s <= '9') {
        n = n * 10 + (size_t)(*s - '0');
        s++;
    }
    if (*s == 'k' || *s == 'K') n *= 1024;
    else if (*s == 'm' || *s == 'M') n *= 1024 * 1024;
    else if (*s == 'g' || *s == 'G') n *= 1024 * 1024 * 1024;
    return n;
}

void nbx_gc_init_env(void) {
    const char *s = getenv("NB_GC");
    if (s == NULL || *s == '\0') {
        nbx_gc_on = 1;
        return;
    }
    if (strcmp(s, "0") == 0 || strcmp(s, "off") == 0) {
        nbx_gc_on = 0;
        return;
    }
    nbx_gc_on = 1;
    if (strcmp(s, "stress") == 0) {
        nbx_gc_stress = 1;
        return;
    }
    if (*s >= '0' && *s <= '9') {
        size_t lim = gc_env_limit(s);
        if (lim > 0) { nbx_gc_limit = lim; nbx_gc_limit_fixed = 1; }
    }
}

void nb_gc_enable(void) {
    nbx_gc_on = 1;
}

void nb_gc_limit(int64_t bytes) {
    if (bytes == 0) {
        nbx_gc_on = 0;
        return;
    }
    if (bytes < 0) {
        nbx_gc_on = 1;
        return;
    }
    nbx_gc_limit = (size_t)bytes;
    nbx_gc_limit_fixed = 1;
}

int64_t nb_gc_on(void) {
    return nbx_gc_on ? 1 : 0;
}

int64_t nb_gc_live_bytes(void) {
    return (int64_t)nbx_gc_live;
}

int64_t nb_gc_collections(void) {
    return nbx_gc_count;
}

void nb_gc_set_stack_base(void *p) {
    nbx_stack_base = p;
}

void nb_gc_add_root(NbVal *slot) {
    if (nbx_gc_root_count == nbx_gc_root_cap) {
        int64_t nc = nbx_gc_root_cap ? nbx_gc_root_cap * 2 : 128;
        NbVal **nr = (NbVal **)realloc(nbx_gc_roots, (size_t)nc * sizeof(*nr));
        if (nr == NULL) nbx_oom();
        nbx_gc_roots = nr;
        nbx_gc_root_cap = nc;
    }
    nbx_gc_roots[nbx_gc_root_count++] = slot;
}

void nb_gc_add_globals(NbVal *const *roots, int64_t n) {
    int64_t i = 0;
    if (n <= 0) return;
    if (nbx_gc_root_count + n > nbx_gc_root_cap) {
        int64_t nc = nbx_gc_root_cap ? nbx_gc_root_cap * 2 : 128;
        while (nc < nbx_gc_root_count + n) nc *= 2;
        {
            NbVal **nr = (NbVal **)realloc(nbx_gc_roots, (size_t)nc * sizeof(*nr));
            if (nr == NULL) nbx_oom();
            nbx_gc_roots = nr;
            nbx_gc_root_cap = nc;
        }
    }
    while (i < n) {
        nbx_gc_roots[nbx_gc_root_count++] = (NbVal *)roots[i];
        i++;
    }
}

static int64_t gc_collect_impl(int major);

void *nbx_gc_alloc_kind(int kind, size_t n) {
    NbxGcHdr *h;
    if (n > SIZE_MAX - sizeof(NbxGcHdr)) nbx_oom();
    n = (n + 15) & ~(size_t)15;
    if (n == 0) n = 16;
    if (nbx_gc_in_gc == 0) {
#ifdef NBX_GC_STRESS
        gc_collect_impl(1);
#else
        if (nbx_gc_stress) gc_collect_impl(1);
        else if (nbx_gc_limit_fixed) {
            if (nbx_gc_since >= nbx_gc_limit) gc_collect_impl(1);
        } else {
            if (nbx_gc_since >= NBX_GC_MINOR_LIMIT) {
                if (nbx_gc_old_bytes >= nbx_gc_major_trig) gc_collect_impl(1);
                else gc_collect_impl(0);
            }
        }
#endif
    }
    {
        int cls = nbx_gc_free_class(n);
        if (cls >= 0 && nbx_gc_free[cls] != NULL) {
            h = nbx_gc_free[cls];
            nbx_gc_free[cls] = h->next;
            if (h->flags & NBX_GC_FLAG_SLAB) {
                h->flags = NBX_GC_FLAG_SLAB | NBX_GC_FLAG_LIVE;
                ((NbxGcSlab *)((uintptr_t)h & ~(uintptr_t)(NBX_GC_SLAB_BYTES - 1)))->has_young = 1;
            } else {
                nbx_gc_free_bytes -= h->size;
                h->flags = NBX_GC_FLAG_LIVE;
            }
        } else if (n <= NBX_GC_SLAB_MAX_OBJ) {
            h = nbx_gc_slab_alloc(cls, n);
            ((NbxGcSlab *)((uintptr_t)h & ~(uintptr_t)(NBX_GC_SLAB_BYTES - 1)))->has_young = 1;
        } else {
            h = (NbxGcHdr *)malloc(sizeof(NbxGcHdr) + n);
            if (h == NULL) nbx_oom();
            h->flags = NBX_GC_FLAG_LIVE;
        }
    }
    h->size = n;
    h->mark = 0;
    h->kind = (uint8_t)kind;
    nbx_gc_since += n;
    nbx_gc_live += n;
    nbx_gc_live_count++;
    if ((h->flags & NBX_GC_FLAG_SLAB) == 0) {
        h->next = nbx_gc_list;
        nbx_gc_list = h;
        gc_hash_insert(h);
        nbx_gc_hash_count++;
    }
    {
        uintptr_t a = (uintptr_t)(h + 1);
        uintptr_t e = a + n;
        if (a < nbx_gc_lo) nbx_gc_lo = a;
        if (e > nbx_gc_hi) nbx_gc_hi = e;
    }
    return (void *)(h + 1);
}

void *nbx_gc_alloc(size_t n) {
    return nbx_gc_alloc_kind(NBX_GC_BLOB, n);
}

static void gc_mark_child(NbxGcHdr *owner, uintptr_t p) {
    uintptr_t a = (uintptr_t)(owner + 1);
    if (p == 0) return;
    if (p >= a && p < a + owner->size) return;
    gc_mark_ptr(p);
}

static int64_t gc_collect_impl(int major) {
    NbxGcHdr *h;
    size_t n = 0, i;
    int64_t freed = 0;
    const char *stats_env = getenv("NB_GC_STATS");
    int do_stats = (stats_env != NULL && stats_env[0] == '1');
    clock_t t0 = 0, t1 = 0, t2 = 0;
    if (!nbx_gc_on || nbx_gc_in_gc) return 0;
    if (nbx_stack_base == NULL) return 0;
    if (do_stats) t0 = clock();
    nbx_gc_in_gc = 1;
    (void)n;
    (void)i;
    nbx_gc_stack_n = 0;
    if (major) {
        NbxGcHdr *cur;
        NbxGcSlab *s;
        for (cur = nbx_gc_list; cur != NULL; cur = cur->next) {
            cur->flags &= (uint8_t)~(NBX_GC_FLAG_OLD | NBX_GC_FLAG_REM);
            cur->mark = 0;
        }
        for (s = nbx_gc_slabs; s != NULL; s = s->next) {
            uintptr_t p = s->base;
            uintptr_t lim = s->base + s->used;
            size_t stride = s->stride;
            while (p < lim) {
                NbxGcHdr *sh = (NbxGcHdr *)p;
                sh->flags &= (uint8_t)~(NBX_GC_FLAG_OLD | NBX_GC_FLAG_REM);
                sh->mark = 0;
                p += stride;
            }
        }
        nbx_gc_rem_n = 0;
        nbx_gc_old_bytes = 0;
        nbx_gc_old_count = 0;
    } else {
        for (i = 0; i < nbx_gc_rem_n; i++) {
            NbxGcHdr *rh = nbx_gc_rem[i];
            rh->flags &= (uint8_t)~NBX_GC_FLAG_REM;
            if (rh->flags & NBX_GC_FLAG_LIVE) {
                gc_push_rem_root(rh);
            }
        }
        nbx_gc_rem_n = 0;
    }
    gc_scan_stack();
    gc_scan_globals();
    nbx_gc_scan_arena(gc_mark_ptr);
    i = 0;
    while (i < nbx_gc_stack_n) {
        NbxGcHdr *cur = nbx_gc_stack[i++];
        void *data = (void *)(cur + 1);
        if (cur->kind == NBX_GC_STR) {
            NbStr *st = (NbStr *)data;
            gc_mark_child(cur, (uintptr_t)st->bytes);
        } else if (cur->kind == NBX_GC_ARR) {
            NbArr *a = (NbArr *)data;
            int64_t j;
            gc_mark_child(cur, (uintptr_t)a->items);
            if (a->items != NULL) {
                j = 0;
                while (j < a->len) { gc_mark_val(a->items[j]); j++; }
            }
        } else if (cur->kind == NBX_GC_REC) {
            NbRec *r = (NbRec *)data;
            int64_t j;
            gc_mark_child(cur, (uintptr_t)r->shape);
            gc_mark_child(cur, (uintptr_t)r->vals);
            if (r->shape != NULL && r->vals != NULL) {
                j = 0;
                while (j < r->shape->n) { gc_mark_val(r->vals[j]); j++; }
            }
        } else if (cur->kind == NBX_GC_SCOPE) {
            NScope *sc = (NScope *)data;
            int64_t j;
            gc_mark_child(cur, (uintptr_t)sc->parent);
            gc_mark_child(cur, (uintptr_t)sc->slots);
            if (sc->slots != NULL) {
                j = 0;
                while (j < sc->n) { gc_mark_val(sc->slots[j]); j++; }
            }
        } else if (cur->kind == NBX_GC_CLOSURE) {
            NbClosure *cl = (NbClosure *)data;
            gc_mark_child(cur, (uintptr_t)cl->env);
        } else if (cur->kind == NBX_GC_HANDLE) {
            NbHandle *hd = (NbHandle *)data;
            gc_mark_child(cur, (uintptr_t)hd->p);
        } else if (cur->kind == NBX_GC_SHAPE) {
            NbShape *sh = (NbShape *)data;
            int64_t j;
            gc_mark_ptr((uintptr_t)sh->names);
            gc_mark_ptr((uintptr_t)sh->klens);
            if (sh->names != NULL) {
                j = 0;
                while (j < sh->n) {
                    gc_mark_ptr((uintptr_t)sh->names[j]);
                    j++;
                }
            }
        }
    }
    if (do_stats) t1 = clock();
    if (major) {
        NbxGcHdr **pp = &nbx_gc_list;
        uintptr_t new_lo = (uintptr_t)-1;
        uintptr_t new_hi = 0;
        while (*pp != NULL) {
            NbxGcHdr *cur = *pp;
            if (!cur->mark) {
                *pp = cur->next;
                nbx_gc_live -= cur->size;
                if (nbx_gc_live_count > 0) nbx_gc_live_count--;
                gc_hash_remove(cur);
                if (nbx_gc_hash_count > 0) nbx_gc_hash_count--;
                {
                    int cls = nbx_gc_free_class(cur->size);
                    if (cls >= 0 && nbx_gc_free_bytes + cur->size <= NBX_GC_FREE_MAX_BYTES) {
                        cur->next = nbx_gc_free[cls];
                        nbx_gc_free[cls] = cur;
                        nbx_gc_free_bytes += cur->size;
                    } else {
                        free(cur);
                    }
                }
                freed++;
            } else {
                uintptr_t a = (uintptr_t)(cur + 1);
                uintptr_t e = a + cur->size;
                if (a < new_lo) new_lo = a;
                if (e > new_hi) new_hi = e;
                cur->mark = 0;
                cur->flags |= NBX_GC_FLAG_OLD;
                nbx_gc_old_bytes += cur->size;
                nbx_gc_old_count++;
                pp = &cur->next;
            }
        }
        memset(&nbx_gc_free[1], 0, (NBX_GC_SLAB_CLASSES - 1) * sizeof(nbx_gc_free[0]));
        {
            NbxGcSlab **sp = &nbx_gc_slabs;
            while (*sp != NULL) {
                NbxGcSlab *cur_s = *sp;
                uintptr_t p = cur_s->base;
                uintptr_t lim = cur_s->base + cur_s->used;
                size_t stride = cur_s->stride;
                int cls = cur_s->cls;
                NbxGcHdr *saved_fl = nbx_gc_free[cls];
                NbxGcHdr *fl = saved_fl;
                size_t live_in_slab = 0;
                cur_s->has_young = 0;
                while (p < lim) {
                    NbxGcHdr *cur = (NbxGcHdr *)p;
                    if (cur->mark) {
                        uintptr_t a = (uintptr_t)(cur + 1);
                        uintptr_t e = a + cur->size;
                        if (a < new_lo) new_lo = a;
                        if (e > new_hi) new_hi = e;
                        cur->mark = 0;
                        cur->flags |= NBX_GC_FLAG_OLD;
                        nbx_gc_old_bytes += cur->size;
                        nbx_gc_old_count++;
                        live_in_slab++;
                    } else {
                        if (cur->flags & NBX_GC_FLAG_LIVE) {
                            cur->flags &= (uint8_t)~NBX_GC_FLAG_LIVE;
                            nbx_gc_live -= cur->size;
                            if (nbx_gc_live_count > 0) nbx_gc_live_count--;
                            freed++;
                        }
                        cur->next = fl;
                        fl = cur;
                    }
                    p += stride;
                }
                if (live_in_slab == 0 && cur_s != nbx_gc_slab_cur[cls]) {
                    nbx_gc_free[cls] = saved_fl;
                    *sp = cur_s->next;
                    nbx_page_remove(cur_s);
                    nbx_aligned_slab_free(cur_s);
                } else {
                    nbx_gc_free[cls] = fl;
                    sp = &cur_s->next;
                }
            }
        }
        nbx_gc_lo = new_lo;
        nbx_gc_hi = new_hi;
        if (nbx_gc_hash_cap > 1024 && nbx_gc_hash_count * 8 < nbx_gc_hash_cap) {
            size_t target = nbx_gc_hash_cap;
            while (target > 1024 && nbx_gc_hash_count * 4 < target) {
                target /= 2;
            }
            if (target < nbx_gc_hash_cap) {
                gc_hash_rehash(target);
            }
        }
        nbx_gc_major_trig = nbx_gc_live * 2;
        if (nbx_gc_major_trig < NBX_GC_DEFAULT_LIMIT) nbx_gc_major_trig = NBX_GC_DEFAULT_LIMIT;
    } else {
        NbxGcHdr **pp = &nbx_gc_list;
        NbxGcSlab *cur_s;
        while (*pp != NULL) {
            NbxGcHdr *cur = *pp;
            if (cur->flags & NBX_GC_FLAG_OLD) {
                pp = &cur->next;
            } else if (!cur->mark) {
                *pp = cur->next;
                nbx_gc_live -= cur->size;
                if (nbx_gc_live_count > 0) nbx_gc_live_count--;
                gc_hash_remove(cur);
                if (nbx_gc_hash_count > 0) nbx_gc_hash_count--;
                {
                    int cls = nbx_gc_free_class(cur->size);
                    if (cls >= 0 && nbx_gc_free_bytes + cur->size <= NBX_GC_FREE_MAX_BYTES) {
                        cur->next = nbx_gc_free[cls];
                        nbx_gc_free[cls] = cur;
                        nbx_gc_free_bytes += cur->size;
                    } else {
                        free(cur);
                    }
                }
                freed++;
            } else {
                cur->mark = 0;
                cur->flags |= NBX_GC_FLAG_OLD;
                nbx_gc_old_bytes += cur->size;
                nbx_gc_old_count++;
                pp = &cur->next;
            }
        }
        for (cur_s = nbx_gc_slabs; cur_s != NULL; cur_s = cur_s->next) {
            if (!cur_s->has_young) continue;
            {
                uintptr_t p = cur_s->base;
                uintptr_t lim = cur_s->base + cur_s->used;
                size_t stride = cur_s->stride;
                int cls = cur_s->cls;
                NbxGcHdr *fl = nbx_gc_free[cls];
                cur_s->has_young = 0;
                while (p < lim) {
                    NbxGcHdr *cur = (NbxGcHdr *)p;
                    if ((cur->flags & NBX_GC_FLAG_OLD) == 0) {
                        if (cur->mark) {
                            cur->mark = 0;
                            cur->flags |= NBX_GC_FLAG_OLD;
                            nbx_gc_old_bytes += cur->size;
                            nbx_gc_old_count++;
                        } else if (cur->flags & NBX_GC_FLAG_LIVE) {
                            cur->flags &= (uint8_t)~NBX_GC_FLAG_LIVE;
                            nbx_gc_live -= cur->size;
                            if (nbx_gc_live_count > 0) nbx_gc_live_count--;
                            cur->next = fl;
                            fl = cur;
                            freed++;
                        }
                    }
                    p += stride;
                }
                nbx_gc_free[cls] = fl;
            }
        }
    }
    if (do_stats) {
        t2 = clock();
        fprintf(stderr,
                "[gc #%lld %s] mark=%.1fms sweep=%.1fms freed=%lld live=%zuMB old=%zuMB objs=%zu\n",
                (long long)nbx_gc_count + 1,
                major ? "MAJ" : "min",
                1000.0 * (double)(t1 - t0) / (double)CLOCKS_PER_SEC,
                1000.0 * (double)(t2 - t1) / (double)CLOCKS_PER_SEC,
                (long long)freed,
                nbx_gc_live / (1024 * 1024),
                nbx_gc_old_bytes / (1024 * 1024),
                nbx_gc_live_count);
    }
    nbx_gc_live_last = nbx_gc_live;
    nbx_gc_since = 0;
    nbx_gc_count++;
    nbx_gc_in_gc = 0;
    return freed;
}

int64_t nb_gc_collect(void) {
    return gc_collect_impl(1);
}
