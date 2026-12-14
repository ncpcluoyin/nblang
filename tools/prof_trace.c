/* ==================================================================
 * prof_trace.c - 函数级计时（tools/prof.py 的 trace 模式，Windows 也能用）
 * ==================================================================
 *
 * 平台的现实：SIGPROF/ITIMER_PROF 是 POSIX 的（prof_shim.c 只在
 * Linux/macOS/Termux 可用），而 MSYS2 的 gprof 采样在这套环境上**采不到样本**
 * （实测连一个空转程序都是空表）。于是留了这条纯 C11 的路：
 *
 *   gcc -finstrument-functions → 每个函数进出各回调一次
 *     __cyg_profile_func_enter / __cyg_profile_func_exit
 *
 * 回调里用 timespec_get 记时间，维护一条影子栈算出**自用时间**（扣掉子调用），
 * 退出时把 (函数地址, 调用次数, 自用秒数) 写到 $NB_PROF_OUT。地址到函数名的
 * 映射交给 prof.py（用 nm，两边一致）。
 *
 * 代价：每次调用两次 timespec_get，整体慢 3~5 倍。所以**只能看占比，不能看
 * 绝对时间**；要绝对时间用 tests/perf.py，要精确采样用 posix 模式。
 *
 * 本文件的函数全部 no_instrument_function，否则会递归到爆栈。
 * ================================================================== */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <stdint.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#define PROF_SLOTS 4096
#define PROF_STACK (1 << 16)

typedef struct {
    uintptr_t fn;
    long calls;
    double self;
} ProfRow;

typedef struct {
    uintptr_t fn;
    double start;
    double child;
} ProfFrame;

static ProfRow prof_rows[PROF_SLOTS];
static int prof_nrows;
static ProfFrame prof_stack[PROF_STACK];
static int prof_depth;
static int prof_on = 1;

/* 产物是 PIE：记录模块基址，dump 里给的是"静态地址"（基址已减掉）。 */
__attribute__((no_instrument_function))
static uintptr_t prof_base(void) {
#if defined(_WIN32)
    return (uintptr_t)GetModuleHandleA(NULL);
#else
    Dl_info info;
    if (dladdr((void *)&prof_base, &info)) return (uintptr_t)info.dli_fbase;
    return 0;
#endif
}

__attribute__((no_instrument_function))
static double prof_now(void) {
    struct timespec ts;
    timespec_get(&ts, TIME_UTC);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

__attribute__((no_instrument_function))
static ProfRow *prof_row(uintptr_t fn) {
    unsigned slot = (unsigned)((fn >> 2) % PROF_SLOTS);
    while (prof_rows[slot].fn != 0 && prof_rows[slot].fn != fn) {
        slot = (slot + 1) % PROF_SLOTS;
        if (slot == 0) return NULL;
    }
    if (prof_rows[slot].fn == 0) {
        prof_rows[slot].fn = fn;
        prof_nrows++;
    }
    return &prof_rows[slot];
}

__attribute__((no_instrument_function))
void __cyg_profile_func_enter(void *this_fn, void *call_site) {
    double t;
    (void)call_site;
    if (!prof_on || prof_depth >= PROF_STACK - 1) return;
    t = prof_now();
    prof_stack[prof_depth].fn = (uintptr_t)this_fn;
    prof_stack[prof_depth].start = t;
    prof_stack[prof_depth].child = 0.0;
    prof_depth++;
}

__attribute__((no_instrument_function))
void __cyg_profile_func_exit(void *this_fn, void *call_site) {
    ProfRow *row;
    double total;
    (void)call_site;
    if (!prof_on || prof_depth <= 0) return;
    prof_depth--;
    total = prof_now() - prof_stack[prof_depth].start;
    row = prof_row((uintptr_t)this_fn);
    if (row != NULL) {
        row->calls++;
        row->self += total - prof_stack[prof_depth].child;
    }
    if (prof_depth > 0) prof_stack[prof_depth - 1].child += total;
}

__attribute__((no_instrument_function))
static void prof_dump(void) {
    const char *path = getenv("NB_PROF_OUT");
    FILE *out;
    int i;

    prof_on = 0;
    if (path == NULL) return;
    out = fopen(path, "w");
    if (out == NULL) return;
    /* PIE：dump 里是运行期地址。用本文件里一个**非 static** 函数的地址当锚，
     * prof.py 用 nm 里它的静态地址算出重定位偏移。 */
    /* 两个锚：模块运行期基址（信息用）+ 一个**非 static** 函数的运行期地址。
     * 后者减去 nm 里它的静态地址 = 重定位偏移，prof.py 用它把其余地址对齐。
     * （mingw 的 COFF 符号表里没有 static 函数，所以只能锚全局符号。） */
    fprintf(out, "#base %llx\n", (unsigned long long)prof_base());
    fprintf(out, "#anchor %llx __cyg_profile_func_enter\n",
            (unsigned long long)(uintptr_t)&__cyg_profile_func_enter);
    for (i = 0; i < PROF_SLOTS; i++) {
        if (prof_rows[i].fn != 0 && prof_rows[i].calls > 0)
            fprintf(out, "%llx %ld %.9f\n",
                    (unsigned long long)prof_rows[i].fn,
                    prof_rows[i].calls, prof_rows[i].self);
    }
    fclose(out);
}

__attribute__((destructor, no_instrument_function))
static void prof_fini(void) {
    prof_dump();
}
