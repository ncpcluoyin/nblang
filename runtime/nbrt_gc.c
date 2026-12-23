#include "nbrt_internal.h"

#include <setjmp.h>
#include <stdlib.h>
#include <string.h>

typedef struct NbxGcHdr {
    struct NbxGcHdr *next;
    size_t size;
    uint32_t mark;
    uint32_t magic;
    int32_t kind;
    uint32_t pad;
} NbxGcHdr;

#define NBX_GC_MAGIC 0x47434844u
#define NBX_GC_DEFAULT_LIMIT ((size_t)64 * 1024 * 1024)

int nbx_gc_on = 1;
void *nbx_stack_base;
static NbxGcHdr *nbx_gc_list;
static size_t nbx_gc_since;
static size_t nbx_gc_limit = NBX_GC_DEFAULT_LIMIT;
static size_t nbx_gc_live;
static int64_t nbx_gc_count;
static int nbx_gc_in_gc;
static int nbx_gc_stress;

static NbVal **nbx_gc_roots;
static int64_t nbx_gc_root_count;
static int64_t nbx_gc_root_cap;

static NbxGcHdr **nbx_gc_sorted;
static size_t nbx_gc_sorted_n;
static size_t nbx_gc_sorted_cap;
static NbxGcHdr **nbx_gc_sort_tmp;
static size_t nbx_gc_sort_tmp_cap;

#define NBX_GC_FREE_CLASSES 512
#define NBX_GC_FREE_MAX_BYTES ((size_t)16 * 1024 * 1024)
static NbxGcHdr *nbx_gc_free[NBX_GC_FREE_CLASSES];
static size_t nbx_gc_free_bytes;
static uintptr_t nbx_gc_lo;
static uintptr_t nbx_gc_hi;

static int nbx_gc_free_class(size_t n) {
    size_t c = n / 16;
    if (c >= NBX_GC_FREE_CLASSES) return -1;
    return (int)c;
}

static NbxGcHdr **nbx_gc_stack;
static size_t nbx_gc_stack_n;
static size_t nbx_gc_stack_cap;

static uint32_t gc_sort_cnt[65536];
static uint32_t gc_sort_pos[65536];

static void gc_radix_sort(NbxGcHdr **a, NbxGcHdr **tmp, size_t n) {
    NbxGcHdr **src = a;
    NbxGcHdr **dst = tmp;
    size_t pass;
    if (n < 2) return;
    for (pass = 0; pass < sizeof(uintptr_t) / 2; pass++) {
        size_t i;
        size_t acc = 0;
        int b;
        memset(gc_sort_cnt, 0, sizeof(gc_sort_cnt));
        for (i = 0; i < n; i++) {
            uintptr_t key = (uintptr_t)(src[i] + 1);
            gc_sort_cnt[(key >> (pass * 16)) & 0xffffu]++;
        }
        for (b = 0; b < 65536; b++) {
            gc_sort_pos[b] = (uint32_t)acc;
            acc += gc_sort_cnt[b];
        }
        for (i = 0; i < n; i++) {
            uintptr_t key = (uintptr_t)(src[i] + 1);
            unsigned idx = (unsigned)((key >> (pass * 16)) & 0xffffu);
            dst[gc_sort_pos[idx]++] = src[i];
        }
        {
            NbxGcHdr **sw = src;
            src = dst;
            dst = sw;
        }
    }
    if (src != a) memcpy(a, src, n * sizeof(*a));
}

static void gc_push(NbxGcHdr *h) {
    if (h == NULL || h->mark) return;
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

static void gc_mark_ptr(uintptr_t w) {
    size_t lo = 0, hi = nbx_gc_sorted_n;
    if (w == 0 || nbx_gc_sorted_n == 0) return;
    if (w < nbx_gc_lo || w >= nbx_gc_hi) return;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        uintptr_t a = (uintptr_t)(nbx_gc_sorted[mid] + 1);
        if (a <= w) lo = mid + 1;
        else hi = mid;
    }
    if (lo == 0) return;
    {
        NbxGcHdr *h = nbx_gc_sorted[lo - 1];
        uintptr_t a = (uintptr_t)(h + 1);
        if (w >= a && w < a + h->size) gc_push(h);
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
        if (lim > 0) nbx_gc_limit = lim;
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

void *nbx_gc_alloc_kind(int kind, size_t n) {
    NbxGcHdr *h;
    if (n > SIZE_MAX - 16) nbx_oom();
    n = (n + 15) & ~(size_t)15;
    if (n == 0) n = 16;
    if (nbx_gc_in_gc == 0) {
#ifdef NBX_GC_STRESS
        nb_gc_collect();
#else
        if (nbx_gc_stress) nb_gc_collect();
        else if (nbx_gc_since >= nbx_gc_limit) nb_gc_collect();
#endif
    }
    {
        int cls = nbx_gc_free_class(n);
        if (cls >= 0 && nbx_gc_free[cls] != NULL) {
            h = nbx_gc_free[cls];
            nbx_gc_free[cls] = h->next;
            nbx_gc_free_bytes -= h->size;
        } else {
            h = (NbxGcHdr *)malloc(sizeof(NbxGcHdr) + n);
            if (h == NULL) nbx_oom();
        }
    }
    h->next = nbx_gc_list;
    h->size = n;
    h->mark = 0;
    h->magic = NBX_GC_MAGIC;
    h->kind = kind;
    nbx_gc_list = h;
    nbx_gc_since += n;
    nbx_gc_live += n;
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

int64_t nb_gc_collect(void) {
    NbxGcHdr *h;
    size_t n = 0, i;
    int64_t freed = 0;
    if (!nbx_gc_on || nbx_gc_in_gc) return 0;
    if (nbx_stack_base == NULL) return 0;
    nbx_gc_in_gc = 1;
    nbx_gc_lo = (uintptr_t)-1;
    nbx_gc_hi = 0;
    h = nbx_gc_list;
    while (h != NULL) {
        uintptr_t a = (uintptr_t)(h + 1);
        uintptr_t e = a + h->size;
        if (a < nbx_gc_lo) nbx_gc_lo = a;
        if (e > nbx_gc_hi) nbx_gc_hi = e;
        n++;
        h = h->next;
    }
    if (n > nbx_gc_sorted_cap) {
        size_t nc = nbx_gc_sorted_cap ? nbx_gc_sorted_cap : 256;
        while (nc < n) nc *= 2;
        nbx_gc_sorted = (NbxGcHdr **)realloc(nbx_gc_sorted, nc * sizeof(*nbx_gc_sorted));
        if (nbx_gc_sorted == NULL) nbx_oom();
        nbx_gc_sorted_cap = nc;
    };
    if (n > nbx_gc_sort_tmp_cap) {
        size_t nc = nbx_gc_sort_tmp_cap ? nbx_gc_sort_tmp_cap : 256;
        while (nc < n) nc *= 2;
        nbx_gc_sort_tmp = (NbxGcHdr **)realloc(nbx_gc_sort_tmp, nc * sizeof(*nbx_gc_sort_tmp));
        if (nbx_gc_sort_tmp == NULL) nbx_oom();
        nbx_gc_sort_tmp_cap = nc;
    };
    nbx_gc_sorted_n = n;
    i = 0;
    h = nbx_gc_list;
    while (h != NULL) { nbx_gc_sorted[i++] = h; h = h->next; }
    gc_radix_sort(nbx_gc_sorted, nbx_gc_sort_tmp, n);
    nbx_gc_stack_n = 0;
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
    {
        NbxGcHdr **pp = &nbx_gc_list;
        while (*pp != NULL) {
            NbxGcHdr *cur = *pp;
            if (!cur->mark) {
                *pp = cur->next;
                nbx_gc_live -= cur->size;
                cur->magic = 0;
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
                pp = &cur->next;
            }
        }
    }
    nbx_gc_sorted_n = 0;
    nbx_gc_since = 0;
    nbx_gc_count++;
    nbx_gc_in_gc = 0;
    return freed;
}
