/* ==================================================================
 * prof_win.c - Windows 上的统计采样（tools/prof.py 的 winsample 模式）
 * ==================================================================
 *
 * POSIX 那边靠 SIGPROF + setitimer；Windows 没有等价物（gprof 的采样在
 * MSYS2 上实测是坏的）。这里用最原始也最可靠的办法：
 *
 *   起一个 watch 线程，每 1 ms 挂起主线程 → GetThreadContext 读 RIP →
 *   恢复。只读寄存器、不分配内存，所以不会和被测程序抢堆锁。
 *
 * 采样是**统计式**的，没有被调用开销放大（对比 trace 模式：每次调用两次
 * timespec_get，会把调用密集型代码的占比拉高 3~5 倍）。机器码仍然是
 * -O2 的，静态 inline 会算在被内联进的那个函数头上。
 *
 * 地址：dump 里给运行期地址，外加 #anchor（一个非 static 函数的运行期地址）
 * 与 #base（模块基址）。prof.py 用 nm 里 anchor 的静态地址算出重定位偏移，
 * 再用 addr2line(DWARF) 落到函数名——mingw 的 COFF 符号表里没有 static 函数。
 * ================================================================== */

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <mmsystem.h>
#include <psapi.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define PROF_MAX (1 << 20)

static uintptr_t prof_pc[PROF_MAX];
/* 除了 RIP 还记 RSP：栈用了多少是"数据放栈上"这条路的真实代价指标
 * （栈基址 - 观测到的最小 RSP）。 */
static uintptr_t prof_sp[PROF_MAX];
static volatile LONG prof_n;
static volatile LONG prof_on = 1;
static DWORD prof_tid;
static uintptr_t prof_stack_base;
static uintptr_t prof_stack_limit;

static DWORD WINAPI prof_watch(LPVOID unused) {
    (void)unused;
    while (prof_on) {
        HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT,
                                   FALSE, prof_tid);
        if (thread != NULL) {
            if (SuspendThread(thread) != (DWORD)-1) {
                CONTEXT ctx;
                ctx.ContextFlags = CONTEXT_CONTROL;
                if (GetThreadContext(thread, &ctx)) {
                    LONG i = InterlockedIncrement(&prof_n) - 1;
                    if (i >= 0 && i < PROF_MAX) {
                        prof_pc[i] = (uintptr_t)ctx.Rip;
                        prof_sp[i] = (uintptr_t)ctx.Rsp;
                    }
                }
                ResumeThread(thread);
            }
            CloseHandle(thread);
        }
        Sleep(1);
    }
    return 0;
}

/* 非 static：prof.py 拿它在 nm 里的地址当重定位锚。 */
void prof_win_anchor(void) {}

__attribute__((constructor)) static void prof_init(void) {
    HANDLE thread;
    prof_tid = GetCurrentThreadId();
    if (getenv("NB_PROF_OUT") == NULL) return;
    /* 默认定时器精度是 ~15.6 ms；不抬高的话 Sleep(1) 一睡就是 16 ms，
     * 0.6 s 的编译只能采到几十个样本。 */
    timeBeginPeriod(1);
    /* TEB 在 gs:0x30；NT_TIB 的 StackBase 在 +0x08、StackLimit 在 +0x10。
     * mingw 的 winternl.h 里 struct _TEB 不暴露 NtTib，所以直接读偏移。 */
    {
        void *teb;
        __asm__ volatile("movq %%gs:0x30, %0" : "=r"(teb));
        prof_stack_base = *(uintptr_t *)((char *)teb + 0x08);
        prof_stack_limit = *(uintptr_t *)((char *)teb + 0x10);
    }
    thread = CreateThread(NULL, 0, prof_watch, NULL, 0, NULL);
    if (thread != NULL) CloseHandle(thread);
}

__attribute__((destructor)) static void prof_dump(void) {
    const char *path = getenv("NB_PROF_OUT");
    FILE *out;
    LONG count;

    InterlockedExchange(&prof_on, 0);
    timeEndPeriod(1);
    if (path == NULL) return;
    Sleep(5);
    count = prof_n;
    out = fopen(path, "w");
    if (out == NULL) return;
    fprintf(out, "#base %llx\n",
            (unsigned long long)(uintptr_t)GetModuleHandleA(NULL));
    fprintf(out, "#anchor %llx prof_win_anchor\n",
            (unsigned long long)(uintptr_t)&prof_win_anchor);
    {
        /* 栈：基址与观测到的最低 RSP（= 最深用过的地方）。 */
        uintptr_t low = prof_stack_base;
        for (LONG i = 0; i < count && i < PROF_MAX; i++) {
            if (prof_sp[i] != 0 && prof_sp[i] < low) low = prof_sp[i];
        }
        /* TEB.StackLimit 只是当前已提交的下界，不是栈的总保留量。
         * 真正的栈分配范围要用 VirtualQuery 问 AllocationBase。 */
        uintptr_t region = 0, region_size = 0;
        MEMORY_BASIC_INFORMATION mbi;
        if (VirtualQuery((LPCVOID)low, &mbi, sizeof mbi) != 0) {
            region = (uintptr_t)mbi.AllocationBase;
            region_size = (uintptr_t)mbi.RegionSize;
            if (VirtualQuery((LPCVOID)(region + region_size), &mbi,
                             sizeof mbi) != 0
                && (uintptr_t)mbi.AllocationBase == region)
                region_size = (uintptr_t)((char *)mbi.BaseAddress
                                          + mbi.RegionSize
                                          - (char *)region);
        }
        fprintf(out, "#stack %llx %llx %llx %llx\n",
                (unsigned long long)prof_stack_base,
                (unsigned long long)prof_stack_limit,
                (unsigned long long)low,
                (unsigned long long)(prof_stack_base - region));
    }
    {
        PROCESS_MEMORY_COUNTERS pmc;
        if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof pmc)) {
            fprintf(out, "#rss %llu %llu %llu\n",
                    (unsigned long long)pmc.PeakWorkingSetSize,
                    (unsigned long long)pmc.WorkingSetSize,
                    (unsigned long long)pmc.PeakPagefileUsage);
        }
    }
    for (LONG i = 0; i < count && i < PROF_MAX; i++) {
        if (prof_sp[i] != 0)
            fprintf(out, "%llx %llx\n", (unsigned long long)prof_pc[i],
                    (unsigned long long)prof_sp[i]);
        else
            fprintf(out, "%llx\n", (unsigned long long)prof_pc[i]);
    }
    fclose(out);
}
