/* ==================================================================
 * nbrt_core.c - 运行时核心：平台薄层、arena、panic、启动
 * ==================================================================
 *
 * 物理划分（02 §3 v3.33）：runtime 不再要求"一个 nbrt.o"。这里按职责拆成
 * 五个编译单元，由 build.py / tests/run.py 编成 build/libnbrt.a，链接时
 * 只拉真正用到的成员：
 *
 *   nbrt_core.c  平台薄层、arena、panic、启动（本文件）
 *   nbrt_value.c 值的构造、运算符、字符串/数字原语
 *   nbrt_data.c  作用域/槽位、闭包调用、rec/arr、迭代
 *   nbrt_io.c    文件/终端/环境/命令行/退出
 *   nbrt_ffi.c   FFI glue 辅助（07 §2–§5）
 *
 * 编译器只按符号名引用（02 §3）：拆开只影响链接，不影响生成的 C，也不影
 * 响 fixpoint。跨单元的内部辅助函数声明在 nbrt_internal.h（不嵌入产物）。
 *
 * 本节内容：tag ABI 断言、nb_here、平台 syscall 封装、1MB 块 arena、
 * panic 出口（含 release 模式的位置降级）、启动序列。
 * ================================================================== */

#include "nbrt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#else
#include <unistd.h>
#include <signal.h>
#include <fcntl.h>
#endif
/* -------------------------------------------------------------- *
 * 1. tag 常量与 ABI 断言
 * -------------------------------------------------------------- */

/* NbVal 必须是 16 字节（09 §1）。 */
_Static_assert(sizeof(NbVal) == 16, "NbVal must be 16 bytes");

/* 当前语句位置；由生成的 C 在每条语句前经 nb_set_here 写。零初始化由静态区
 * 保证，nb_startup 里再显式清零一次。 */
NbHere nb_here = {0, 0, 0};

/* -------------------------------------------------------------- *
 * 2. 平台薄层
 * -------------------------------------------------------------- */

/* 尽力全写：成功返回 1，任何一次写失败返回 0。
 * panic 路径直接忽略返回值（不再 panic），nb_write_fd 用它判 broken pipe。 */
int nbx_os_write_all(int64_t fd, const char *p, size_t n) {
#if defined(_WIN32)
    while (n > 0) {
        unsigned int chunk = (n > 0x40000000u) ? 0x40000000u : (unsigned int)n;
        int w = _write((int)fd, p, chunk);
        if (w <= 0) return 0;
        p += (size_t)w;
        n -= (size_t)w;
    }
    return 1;
#else
    while (n > 0) {
        ssize_t w = write((int)fd, p, n);
        if (w <= 0) return 0;
        p += (size_t)w;
        n -= (size_t)w;
    }
    return 1;
#endif
}

/* 一次 read；返回实际字节数，失败 -1。 */
int64_t nbx_os_read(int64_t fd, char *p, size_t n) {
#if defined(_WIN32)
    unsigned int chunk = (n > 0x40000000u) ? 0x40000000u : (unsigned int)n;
    int r = _read((int)fd, p, chunk);
    return r < 0 ? -1 : (int64_t)r;
#else
    ssize_t r = read((int)fd, p, n);
    return r < 0 ? -1 : (int64_t)r;
#endif
}

/* fd 是否终端；返回 0/1。 */
int nbx_os_isatty(int64_t fd) {
#if defined(_WIN32)
    return _isatty((int)fd) != 0;
#else
    return isatty((int)fd) != 0;
#endif
}

/* 路径存在且可读；返回 0/1。路径必须 NUL 结尾。 */
int nbx_os_exists(const char *path) {
#if defined(_WIN32)
    return _access(path, 4) == 0;
#else
    return access(path, R_OK) == 0;
#endif
}

/* open(2)；成功返回 fd，失败 -1。
 *
 * 语言侧按 02 §3 的语义传 POSIX open(2) 的 flags（O_RDONLY=0、
 * O_WRONLY=1、O_CREAT=64、O_TRUNC=512 …），Windows CRT 的 _O_* 常量不同，
 * 所以在 _WIN32 下先翻译，并强制 _O_BINARY（否则 write_file 会做 CRLF 转换）。
 */
int64_t nbx_os_open(const char *path, int64_t flags, int64_t mode) {
#if defined(_WIN32)
    int crt = 0;
    int access_mode = (int)(flags & 3);
    if (access_mode == 0) {
        crt |= _O_RDONLY;
    } else if (access_mode == 1) {
        crt |= _O_WRONLY;
    } else {
        crt |= _O_RDWR;
    }
    if (flags & 64) { crt |= _O_CREAT; }
    if (flags & 512) { crt |= _O_TRUNC; }
    if (flags & 1024) { crt |= _O_APPEND; }
    crt |= _O_BINARY;
    return (int64_t)_open(path, crt, (int)mode);
#else
    return (int64_t)open(path, (int)flags, (mode_t)mode);
#endif
}

/* close(2)；成功 0，失败 -1。 */
int nbx_os_close(int64_t fd) {
#if defined(_WIN32)
    return _close((int)fd);
#else
    return (int)close((int)fd);
#endif
}

/* -------------------------------------------------------------- *
 * 3. arena
 * -------------------------------------------------------------- */

/* 每块 1MB；超过 1MB 的请求单独给一块刚好够的。 */
#define NBX_BLOCK_SIZE ((size_t)1048576)
/* 所有分配按 16 字节对齐。 */
#define NBX_ALIGN ((size_t)16)

typedef struct NbxBlock {
    struct NbxBlock *next;  /* 旧块链，永不回退 */
    size_t used;            /* 已用字节 */
    size_t cap;             /* 可用字节 */
    unsigned char *mem;     /* 16 字节对齐的起点 */
} NbxBlock;

static NbxBlock *nbx_blocks;

/* arena 耗尽：静态串直接写 fd 2 后退出，绝不 malloc、绝不 panic。 */
void nbx_oom(void) {
    static const char msg[] = "panic: out of memory\n";
    (void)nbx_os_write_all(2, msg, sizeof msg - 1);
    _Exit(2);
}

/* bump 分配；n 字节，返回 16 字节对齐的地址。 */
void *nbx_arena_alloc_kind(int kind, size_t n) {
    if (NBX_UNLIKELY(nbx_gc_on)) return nbx_gc_alloc_kind(kind, n);
    return nbx_arena_alloc(n);
}

void *nbx_arena_alloc(size_t n) {
    NbxBlock *b;

    if (NBX_UNLIKELY(nbx_gc_on)) return nbx_gc_alloc_kind(NBX_GC_BLOB, n);
    if (n > SIZE_MAX - NBX_ALIGN) nbx_oom();
    /* 请求按 16 对齐；0 字节也给一个对齐单元，保证返回非 NULL。 */
    n = (n + (NBX_ALIGN - 1)) & ~(NBX_ALIGN - 1);
    if (n == 0) n = NBX_ALIGN;

    b = nbx_blocks;
    if (b != NULL && n <= b->cap - b->used) {
        void *p = b->mem + b->used;
        b->used += n;
        return p;
    }

    /* 新块：块头 + cap + 对齐余量。 */
    {
        size_t cap = (n > NBX_BLOCK_SIZE) ? n : NBX_BLOCK_SIZE;
        NbxBlock *nb;
        unsigned char *raw;
        uintptr_t aligned;

        if (cap > SIZE_MAX - sizeof(NbxBlock) - NBX_ALIGN) nbx_oom();
        nb = (NbxBlock *)malloc(sizeof(NbxBlock) + cap + NBX_ALIGN);
        if (nb == NULL) nbx_oom();
        raw = (unsigned char *)(nb + 1);
        aligned = ((uintptr_t)raw + (uintptr_t)(NBX_ALIGN - 1))
                  & ~(uintptr_t)(NBX_ALIGN - 1);
        nb->next = nbx_blocks;
        nb->used = n;
        nb->cap = cap;
        nb->mem = (unsigned char *)aligned;
        nbx_blocks = nb;
        return nb->mem;
    }
}

/* count * elem 字节的分配；乘法溢出或 count 为负一律算 OOM。 */
void *nbx_alloc_mul(int64_t count, size_t elem) {
    if (count < 0) nbx_oom();
    if (elem != 0 && (uint64_t)count > (uint64_t)(SIZE_MAX / elem)) nbx_oom();
    return nbx_arena_alloc((size_t)count * elem);
}

void nbx_gc_scan_arena(void (*visit)(uintptr_t)) {
    NbxBlock *b = nbx_blocks;
    while (b != NULL) {
        uintptr_t *p = (uintptr_t *)b->mem;
        uintptr_t *end = (uintptr_t *)(b->mem + b->used);
        while (p < end) {
            visit((uintptr_t)*p);
            p++;
        }
        b = b->next;
    }
}

/* -------------------------------------------------------------- *
 * 4. panic
 * -------------------------------------------------------------- */

/* 09 §6：每条语句前一行 nb_set_here(f, l, c)。位置归 runtime 持有，生成代码
 * 只调用这个函数，不直接碰 NbHere 的字段（布局改了也不用重编生成的 C）。 */
void nb_set_here(int64_t file, int64_t line, int64_t col) {
    nb_here.file = file;
    nb_here.line = line;
    nb_here.col = col;
}

/* panic 文本缓冲：前缀 + 消息 + '\n'，总共最多 1024 字节。 */
static char nbx_panic_text[1024];
static size_t nbx_panic_len;

/* vsnprintf 用的消息缓冲（panic 期间不 malloc，所以放静态区）。 */
static char nbx_fmt_text[1024];

static void nbx_panic_byte(char c) {
    if (nbx_panic_len < sizeof nbx_panic_text) nbx_panic_text[nbx_panic_len++] = c;
}

static void nbx_panic_mem(const char *p, size_t n) {
    size_t i;
    for (i = 0; i < n; i++) nbx_panic_byte(p[i]);
}

static void nbx_panic_cstr(const char *p) {
    if (p != NULL) nbx_panic_mem(p, strlen(p));
}

/* 唯一的 panic 出口：拼 "panic: [file:line:col: ]msg\n"，写 fd 2，退出 2。
 * 超过缓冲截断（连换行一起丢）。 */
NBX_NORETURN NBX_COLD static void nbx_panic_emit(const char *msg, size_t len) {
    nbx_panic_len = 0;
    nbx_panic_mem("panic: ", 7);

    if (nb_here.line != 0) {
        const char *file = NULL;
        char num[32];
        int k;

        if (nb_here.file >= 0 && nb_here.file < nb_file_count) {
            file = nb_file_names[(size_t)nb_here.file];
        }
        nbx_panic_cstr(file != NULL ? file : "?");
        nbx_panic_byte(':');
        k = snprintf(num, sizeof num, "%lld", (long long)nb_here.line);
        if (k > 0) nbx_panic_mem(num, (size_t)k < sizeof num ? (size_t)k : sizeof num - 1);
        nbx_panic_byte(':');
        k = snprintf(num, sizeof num, "%lld", (long long)nb_here.col);
        if (k > 0) nbx_panic_mem(num, (size_t)k < sizeof num ? (size_t)k : sizeof num - 1);
        nbx_panic_mem(": ", 2);
    }

    nbx_panic_mem(msg, len);
    nbx_panic_byte('\n');
    (void)nbx_os_write_all(2, nbx_panic_text, nbx_panic_len);
    _Exit(2);
}

/* 以 C 字符串为消息 panic（runtime 自身的错误消息）。 */
NBX_NORETURN NBX_COLD void nb_panic_msg(const char *msg) {
    if (msg == NULL) msg = "";
    nbx_panic_emit(msg, strlen(msg));
}

/* 以 printf 格式为消息 panic；超长截断。 */
NBX_NORETURN NBX_COLD void nb_panic_fmt(const char *fmt, ...) {
    va_list ap;
    int n;
    size_t len;

    if (fmt == NULL) fmt = "";
    va_start(ap, fmt);
    n = vsnprintf(nbx_fmt_text, sizeof nbx_fmt_text, fmt, ap);
    va_end(ap);
    if (n < 0) nbx_panic_emit("format failed", 13);
    len = (size_t)n < sizeof nbx_fmt_text ? (size_t)n : sizeof nbx_fmt_text - 1;
    nbx_panic_emit(nbx_fmt_text, len);
}

/* 语言层 panic(str)：消息是任意字节，可以含 NUL，原样写 stderr。
 * 绑定走 value 角色（02 §3），类型检查与消息都在这里（01 §9.5）。 */
void nb_panic(NbVal v) {
    NbStr *s;

    if (v.tag != NB_TAG_STR)
        nb_panic_fmt("panic: want str, got %s", nbx_tag_name(v.tag));
    s = (NbStr *)v.u.p;
    nbx_panic_emit(s->bytes, (size_t)s->len);
}

/* arity: want N, got M。 */
void nb_panic_arity(int64_t want, int64_t got) {
    nb_panic_fmt("arity: want %lld, got %lld", (long long)want, (long long)got);
}

/* c function <who> failed: <code>。 */
void nb_panic_status(const char *who, int64_t code) {
    nb_panic_fmt("c function %s failed: %lld",
                 who != NULL ? who : "?", (long long)code);
}


/* -------------------------------------------------------------- *
 * 14. 启动
 * -------------------------------------------------------------- */

/* 保存 argv；Windows 把标准流设二进制；POSIX 忽略 SIGPIPE；
 * nb_here 清零（静态区本来就是 0，这里再显式写一遍）。 */
void nb_startup(int argc, char **argv) {
    volatile char stack_marker = 0;
    nbx_stack_base = (void *)&stack_marker;
    nb_here.file = 0;
    nb_here.line = 0;
    nb_here.col = 0;
    nbx_argc = argc;
    nbx_argv = argv;
    nbx_gc_init_env();
#if defined(_WIN32)
    (void)_setmode(0, _O_BINARY);
    (void)_setmode(1, _O_BINARY);
    (void)_setmode(2, _O_BINARY);
#else
    (void)signal(SIGPIPE, SIG_IGN);
#endif
}
