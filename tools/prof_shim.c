/* ==================================================================
 * prof_shim.c - 采样剖析的注入层（tools/prof.py 用，**不进 runtime**）
 * ==================================================================
 *
 * 为什么要它：这台机器上没有 perf / gprof / valgrind，而"编译器的时间花在
 * 哪个函数"是 v3.36 那次 3 倍提速的唯一入口。做法是最小侵入的采样：
 *
 *   1. constructor 里装 SIGPROF + setitimer(ITIMER_PROF, 200us)；
 *   2. 信号处理里把 ucontext 的 PC 记进一个静态数组（只 store，无分配）；
 *   3. destructor 里把「可执行文件基址 + 每个 PC」追加写进 $NB_PROF_OUT。
 *
 * 基址用 dladdr 取（产物默认是 PIE，运行期地址每次都不一样），
 * tools/prof.py 减掉基址后再和 `nm -S` 的静态地址对齐。
 *
 * 注意：信号里只做一次数组写入，所以是 async-signal-safe 的；样本上限
 * PROF_MAX，超了直接丢（剖析不需要精确计数）。
 * ================================================================== */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <ucontext.h>

#define PROF_MAX (1 << 22)

static uintptr_t prof_pc[PROF_MAX];
static volatile int prof_n;

static void prof_handler(int sig, siginfo_t *info, void *uc) {
    ucontext_t *ctx = (ucontext_t *)uc;
    (void)sig;
    (void)info;
    if (prof_n < PROF_MAX) {
#if defined(__aarch64__)
        prof_pc[prof_n++] = (uintptr_t)ctx->uc_mcontext.pc;
#elif defined(__x86_64__)
        prof_pc[prof_n++] = (uintptr_t)ctx->uc_mcontext.gregs[REG_RIP];
#elif defined(__i386__)
        prof_pc[prof_n++] = (uintptr_t)ctx->uc_mcontext.gregs[REG_EIP];
#else
        (void)ctx;
        prof_pc[prof_n++] = 0;
#endif
    }
}

__attribute__((constructor)) static void prof_init(void) {
    struct sigaction sa;
    struct itimerval timer;

    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = prof_handler;
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGPROF, &sa, NULL);

    memset(&timer, 0, sizeof timer);
    timer.it_interval.tv_usec = 200;
    timer.it_value = timer.it_interval;
    setitimer(ITIMER_PROF, &timer, NULL);
}

__attribute__((destructor)) static void prof_dump(void) {
    struct itimerval off;
    const char *path;
    unsigned long base = 0;
    Dl_info info;
    FILE *out;

    memset(&off, 0, sizeof off);
    setitimer(ITIMER_PROF, &off, NULL);

    path = getenv("NB_PROF_OUT");
    if (path == NULL) return;
    out = fopen(path, "a");
    if (out == NULL) return;
    if (dladdr((void *)prof_dump, &info)) base = (unsigned long)info.dli_fbase;
    fprintf(out, "#base %lx\n", base);
    for (int i = 0; i < prof_n; i++) fprintf(out, "%lx\n", (unsigned long)prof_pc[i]);
    fclose(out);
}
