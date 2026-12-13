/* ==================================================================
 * nbrt.c - 运行时实现（nbrt = nblang runtime）
 * ==================================================================
 *
 * 编译单元的分工（spec/02-builtins.md §3、09-lowering.md §1）：
 *
 *   runtime/nbrt.h   公共接口：类型、extern 全局、全部 nb_* 原型。
 *                    它会被**原样嵌进生成的 C**（09 §8：先 #include，
 *                    再 runtime 原型），所以那份文件里不许有注释、
 *                    版本号、include guard —— 否则这些噪音会进产物。
 *   runtime/nbrt.c   本文件：实现。只编成 nbrt 目标文件，与生成的 C
 *                    分开编译后链接。
 *   stage0/runtime_h.py  只负责定位并读取 nbrt.h，把文本交给 emit_c。
 *
 * 构建：
 *
 *     cc -std=c11 -c runtime/nbrt.c -o build/nbrt.o
 *
 * 这里的函数全部是外部链接（签名由 nbrt.h 冻结），只有内部辅助函数是
 * static。改签名 = 改编译器与 runtime 的私有契约，要同时改 nbrt.h、
 * 生成的 C 与 stage0 的降级代码，并重跑全量用例。
 *
 * 实现依赖的生成侧契约（生成的 C 负责定义，本文件只 extern）：
 *
 *     const char *const nb_file_names[] = {...};
 *     const int64_t nb_file_count = N;
 *
 * 本文件定义 nb_here；panic 时用 nb_here.file 去查 nb_file_names 打印
 * `<file>:<line>:<col>`。生成的 C **不直接写 nb_here 的字段**，而是每条
 * 语句前调一次 nb_set_here(f, l, c)（09 §6）：位置归 runtime 管，生成代码
 * 只依赖一个函数调用，不依赖 NbHere 的布局。
 *
 * 实现约定（细节写在各节开头；这里只列跨节的全局约定）：
 *
 *   * NbVal 16 字节：tag 0 int / 1 str / 2 arr / 3 rec / 4 function /
 *     5 null / 6 handle / 7 float；槽位未初始化 tag = -1，u.p 指向
 *     名字 NbStr。tag 常量见 §1。
 *   * arena：1MB 块、16 字节对齐、只增不减；耗尽直接把静态串
 *     "panic: out of memory\n" 写 fd 2 后 _Exit(2)，不 malloc。
 *   * panic：静态 1024 字节缓冲 + vsnprintf，格式
 *     "panic: <file>:<line>:<col>: <msg>\n"；nb_here.line == 0 时退化
 *     为 "panic: <msg>\n"；直接写 fd 2 后 _Exit(2)；消息超长截断。
 *   * 平台：_WIN32 用 <io.h> / <fcntl.h> 的 _read/_write/_isatty/
 *     _access/_open/_close/_setmode；POSIX 用 <unistd.h> 的
 *     read/write/isatty/access/open/close，并在 <signal.h> 里忽略
 *     SIGPIPE。两边都统一走 _Exit。
 *   * panic 消息是契约（测试锁文本，改这里就是改契约）：算术/位运算
 *     类型错 "<op>: want int, got <type>" / "<op>: want int or float,
 *     got <type>"（op = add/sub/mul/div/mod/negate/and/or/xor/
 *     not_bits/shl/shr/not）。
 *
 * 阅读顺序：
 *   1. tag 常量与 ABI 断言
 *   2. 平台薄层（read/write/isatty/access/open/close）
 *   3. arena：1MB 块、16 字节对齐、只增不减
 *   4. panic：静态 1024 字节缓冲 + 直接写 fd 2 + _Exit(2)
 *   5. 类型名、构造器与内部小工具
 *   6. 运算符：整数回绕、float 提升、比较与同一性
 *   7. 作用域/槽位（编译器与 runtime 的私有契约，见 09 §2）
 *   8. 闭包与调用
 *   9. 数据：rec/arr/at/slice/field/keys/len/filled
 *  10. 迭代与 match
 *  11. 字符串/数字原语
 *  12. 系统原语
 *  13. FFI glue 辅助（07 §2–§5）
 *  14. 启动
 */

#include "nbrt.h"

/* nbrt.h 已经带进 stdint.h / stddef.h；这里只补实现用到的其余标准头。 */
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

/* 值的 tag；与 spec/01-semantics.md §2 一致。 */
#define NB_TAG_INT 0
#define NB_TAG_STR 1
#define NB_TAG_ARR 2
#define NB_TAG_REC 3
#define NB_TAG_FUNCTION 4
#define NB_TAG_NULL 5
#define NB_TAG_HANDLE 6
#define NB_TAG_FLOAT 7
/* 作用域槽位未初始化：u.p 指向 NbStr 名字。 */
#define NB_TAG_UNINIT (-1)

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
static int nbx_os_write_all(int64_t fd, const char *p, size_t n) {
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
static int64_t nbx_os_read(int64_t fd, char *p, size_t n) {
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
static int nbx_os_isatty(int64_t fd) {
#if defined(_WIN32)
    return _isatty((int)fd) != 0;
#else
    return isatty((int)fd) != 0;
#endif
}

/* 路径存在且可读；返回 0/1。路径必须 NUL 结尾。 */
static int nbx_os_exists(const char *path) {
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
static int64_t nbx_os_open(const char *path, int64_t flags, int64_t mode) {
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
static int nbx_os_close(int64_t fd) {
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
static void nbx_oom(void) {
    static const char msg[] = "panic: out of memory\n";
    (void)nbx_os_write_all(2, msg, sizeof msg - 1);
    _Exit(2);
}

/* bump 分配；n 字节，返回 16 字节对齐的地址。 */
static void *nbx_arena_alloc(size_t n) {
    NbxBlock *b;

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
static void *nbx_alloc_mul(int64_t count, size_t elem) {
    if (count < 0) nbx_oom();
    if (elem != 0 && (uint64_t)count > (uint64_t)(SIZE_MAX / elem)) nbx_oom();
    return nbx_arena_alloc((size_t)count * elem);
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
static void nbx_panic_emit(const char *msg, size_t len) {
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
void nb_panic_msg(const char *msg) {
    if (msg == NULL) msg = "";
    nbx_panic_emit(msg, strlen(msg));
}

/* 以 printf 格式为消息 panic；超长截断。 */
void nb_panic_fmt(const char *fmt, ...) {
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

static const char *nbx_tag_name(int64_t tag);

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
 * 5. 类型名、构造器与内部小工具
 * -------------------------------------------------------------- */

/* tag -> 类型名；-1 是未初始化槽位，其余未知 tag 统一当 value。 */
static const char *nbx_tag_name(int64_t tag) {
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

/* 引用值 = arr / rec / function / handle。 */
static int nbx_is_ref(int64_t tag) {
    return tag == NB_TAG_ARR || tag == NB_TAG_REC
        || tag == NB_TAG_FUNCTION || tag == NB_TAG_HANDLE;
}

/* 数值 = int / float。 */
static int nbx_is_num(NbVal v) {
    return v.tag == NB_TAG_INT || v.tag == NB_TAG_FLOAT;
}

/* NbVal -> double；调用前必须确认是数值。 */
static double nbx_as_double(NbVal v) {
    return v.tag == NB_TAG_FLOAT ? v.u.f : (double)v.u.i;
}

/* 要求 int；op 是消息里的运算符/函数名。 */
static void nbx_want_int(NbVal v, const char *op) {
    if (v.tag != NB_TAG_INT)
        nb_panic_fmt("%s: want int, got %s", op, nbx_tag_name(v.tag));
}

/* 要求数值；op 是消息里的运算符名。 */
static void nbx_want_num(NbVal v, const char *op) {
    if (!nbx_is_num(v))
        nb_panic_fmt("%s: want int or float, got %s", op, nbx_tag_name(v.tag));
}

/* <who>: want <want>, got <type>；who 为 NULL 时用 "value"。
 * 只在 tag 已确认不符时调用。 */
static void nbx_want_tag(NbVal v, const char *want, const char *who) {
    nb_panic_fmt("%s: want %s, got %s",
                 who != NULL ? who : "value", want, nbx_tag_name(v.tag));
}

/* 语言 int。 */
NbVal nb_int(int64_t i) {
    NbVal v;
    v.tag = NB_TAG_INT;
    v.u.i = i;
    return v;
}

/* 语言 float。 */
NbVal nb_float(double f) {
    NbVal v;
    v.tag = NB_TAG_FLOAT;
    v.u.f = f;
    return v;
}

/* 语言 null。 */
NbVal nb_null(void) {
    NbVal v;
    v.tag = NB_TAG_NULL;
    v.u.i = 0;
    return v;
}

/* 语言 str：**借用**传入字节（codegen 传静态字面量），不拷贝。 */
NbVal nb_str(const char *bytes, int64_t len) {
    NbStr *s;
    NbVal v;

    if (len < 0) nb_panic_msg("str: negative length");
    if (len > 0 && bytes == NULL) nb_panic_msg("str: null data");
    s = (NbStr *)nbx_arena_alloc(sizeof(NbStr));
    s->bytes = (char *)bytes;
    s->len = len;
    v.tag = NB_TAG_STR;
    v.u.p = s;
    return v;
}

/* 把一段字节拷进 arena 再造成 str（用于栈上缓冲/外部内存）。 */
static NbVal nbx_str_copy(const char *bytes, int64_t len) {
    char *buf;
    int64_t i;

    if (len < 0) nb_panic_msg("str: negative length");
    if (len > 0 && bytes == NULL) nb_panic_msg("str: null data");
    buf = (char *)nbx_alloc_mul(len > 0 ? len : 1, 1);
    for (i = 0; i < len; i++) buf[i] = bytes[i];
    return nb_str(buf, len);
}

/* 把一段字节拷进 arena 并补 NUL（路径/环境变量/FFI str 用）。 */
static char *nbx_cstr_copy(const char *p, int64_t len, const char *who) {
    char *buf;
    int64_t i;

    if (len < 0) nb_panic_fmt("%s: negative length", who);
    if (len > 0 && p == NULL) nb_panic_fmt("%s: null data", who);
    if (len >= INT64_MAX) nbx_oom();
    buf = (char *)nbx_alloc_mul(len + 1, 1);
    for (i = 0; i < len; i++) buf[i] = p[i];
    buf[len] = '\0';
    return buf;
}

/* 原语绑定用 value 角色（02 §3）：类型检查在这里做，消息用语言层名字
 * （01 §9.5：不出现 nb_ 前缀）。 */
static int64_t nbx_int_arg(NbVal v, const char *who) {
    if (v.tag != NB_TAG_INT)
        nb_panic_fmt("%s: want int, got %s", who, nbx_tag_name(v.tag));
    return v.u.i;
}

static double nbx_float_arg(NbVal v, const char *who) {
    if (v.tag != NB_TAG_FLOAT)
        nb_panic_fmt("%s: want float, got %s", who, nbx_tag_name(v.tag));
    return v.u.f;
}

/* str 实参：返回 NbStr*。原语不经过 C 边界，允许含 NUL。 */
static NbStr *nbx_str_arg(NbVal v, const char *who) {
    if (v.tag != NB_TAG_STR)
        nb_panic_fmt("%s: want str, got %s", who, nbx_tag_name(v.tag));
    return (NbStr *)v.u.p;
}

/* 需要 C 字符串（路径/环境变量）的 str 实参：含 NUL 会截断，panic
 * "embedded nul"（07 §4 的规则对 syscall 路径同样适用）。 */
static char *nbx_cstr_arg(NbVal v, const char *who) {
    NbStr *s = nbx_str_arg(v, who);
    int64_t i;

    for (i = 0; i < s->len; i++) {
        if (s->bytes[i] == '\0') nb_panic_msg("embedded nul");
    }
    return nbx_cstr_copy(s->bytes, s->len, who);
}

/* ASCII 空白（parse_float 的 trim 用）。 */
static int nbx_is_space(char c) {
    return c == ' ' || c == '\t' || c == '\n'
        || c == '\v' || c == '\f' || c == '\r';
}

/* str 字典序比较：-1/0/1。调用前必须保证两侧都是 str。 */
static int nbx_str_cmp(NbStr *a, NbStr *b) {
    int64_t n = a->len < b->len ? a->len : b->len;
    int c = 0;

    if (n > 0) c = memcmp(a->bytes, b->bytes, (size_t)n);
    if (c < 0) return -1;
    if (c > 0) return 1;
    if (a->len < b->len) return -1;
    if (a->len > b->len) return 1;
    return 0;
}

/* -------------------------------------------------------------- *
 * 6. 运算符
 * -------------------------------------------------------------- */

/* 整数加法：二补数回绕（用无符号算，避免有符号溢出 UB）。 */
NbVal nb_add(NbVal a, NbVal b) {
    nbx_want_num(a, "add");
    nbx_want_num(b, "add");
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT)
        return nb_int((int64_t)((uint64_t)a.u.i + (uint64_t)b.u.i));
    return nb_float(nbx_as_double(a) + nbx_as_double(b));
}

/* 整数减法：二补数回绕。 */
NbVal nb_sub(NbVal a, NbVal b) {
    nbx_want_num(a, "sub");
    nbx_want_num(b, "sub");
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT)
        return nb_int((int64_t)((uint64_t)a.u.i - (uint64_t)b.u.i));
    return nb_float(nbx_as_double(a) - nbx_as_double(b));
}

/* 整数乘法：二补数回绕。 */
NbVal nb_mul(NbVal a, NbVal b) {
    nbx_want_num(a, "mul");
    nbx_want_num(b, "mul");
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT)
        return nb_int((int64_t)((uint64_t)a.u.i * (uint64_t)b.u.i));
    return nb_float(nbx_as_double(a) * nbx_as_double(b));
}

/* 除法：int/int 向零截断，除零 panic，INT64_MIN/-1 回绕为 INT64_MIN；
 * 任一 float 则 IEEE double 除法（除零给 ±inf/NaN，不 panic）。 */
NbVal nb_div(NbVal a, NbVal b) {
    nbx_want_num(a, "div");
    nbx_want_num(b, "div");
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) {
        int64_t x = a.u.i;
        int64_t y = b.u.i;
        if (y == 0) nb_panic_msg("div by zero");
        if (x == INT64_MIN && y == -1) return nb_int(INT64_MIN);
        return nb_int(x / y);
    }
    return nb_float(nbx_as_double(a) / nbx_as_double(b));
}

/* 取余：仅 int；除零 panic；余数符号随被除数；INT64_MIN % -1 == 0。 */
NbVal nb_mod(NbVal a, NbVal b) {
    nbx_want_int(a, "mod");
    nbx_want_int(b, "mod");
    if (b.u.i == 0) nb_panic_msg("div by zero");
    if (a.u.i == INT64_MIN && b.u.i == -1) return nb_int(0);
    return nb_int(a.u.i % b.u.i);
}

/* 一元负：保持类型；INT64_MIN 取负仍是 INT64_MIN（回绕）。 */
NbVal nb_negate(NbVal a) {
    if (a.tag == NB_TAG_INT) return nb_int((int64_t)(0u - (uint64_t)a.u.i));
    if (a.tag == NB_TAG_FLOAT) return nb_float(-a.u.f);
    nb_panic_fmt("negate: want int or float, got %s", nbx_tag_name(a.tag));
    return nb_null();
}

/* 按位与：仅 int。 */
NbVal nb_and(NbVal a, NbVal b) {
    nbx_want_int(a, "and");
    nbx_want_int(b, "and");
    return nb_int(a.u.i & b.u.i);
}

/* 按位或：仅 int。 */
NbVal nb_or(NbVal a, NbVal b) {
    nbx_want_int(a, "or");
    nbx_want_int(b, "or");
    return nb_int(a.u.i | b.u.i);
}

/* 按位异或：仅 int。 */
NbVal nb_xor(NbVal a, NbVal b) {
    nbx_want_int(a, "xor");
    nbx_want_int(b, "xor");
    return nb_int(a.u.i ^ b.u.i);
}

/* 按位取反：仅 int。 */
NbVal nb_not_bits(NbVal a) {
    nbx_want_int(a, "not_bits");
    return nb_int(~a.u.i);
}

/* 左移：仅 int，移位量取 & 63，结果按无符号算再回绕。 */
NbVal nb_shl(NbVal a, NbVal b) {
    nbx_want_int(a, "shl");
    nbx_want_int(b, "shl");
    return nb_int((int64_t)((uint64_t)a.u.i << (unsigned)(b.u.i & 63)));
}

/* 右移：仅 int，移位量取 & 63，算术右移（负数补 1）。 */
NbVal nb_shr(NbVal a, NbVal b) {
    nbx_want_int(a, "shr");
    nbx_want_int(b, "shr");
    return nb_int(a.u.i >> (int)(b.u.i & 63));
}

/* 逻辑非：仅 int；0 -> 1，非 0 -> 0。 */
NbVal nb_not(NbVal a) {
    nbx_want_int(a, "not");
    return nb_int(a.u.i == 0 ? 1 : 0);
}

/* 真值：仅 int，非 int 一律 panic "condition must be int"。 */
int64_t nb_truth(NbVal a) {
    if (a.tag != NB_TAG_INT) nb_panic_msg("condition must be int");
    return a.u.i != 0;
}

/* 可比较性错误：< 之类的操作数不是"数值对"或"str 对"。 */
static void nbx_panic_compare(NbVal a, NbVal b) {
    nb_panic_fmt("cannot compare %s and %s",
                 nbx_tag_name(a.tag), nbx_tag_name(b.tag));
}

/* <：int 对 int 精确比较；其余数值对提升为 double；str 按字节字典序；
 * 其它组合 panic。NaN 走 IEEE（结果 0）。 */
NbVal nb_lt(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i < b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) < nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) < 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

/* <=：同 nb_lt。 */
NbVal nb_le(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i <= b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) <= nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) <= 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

/* >：同 nb_lt。 */
NbVal nb_gt(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i > b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) > nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) > 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

/* >=：同 nb_lt。 */
NbVal nb_ge(NbVal a, NbVal b) {
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i >= b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) >= nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR)
        return nb_int(nbx_str_cmp((NbStr *)a.u.p, (NbStr *)b.u.p) >= 0);
    nbx_panic_compare(a, b);
    return nb_null();
}

/* ==：数值对提升比较、str 按字节、null 只等 null；任一侧是 arr/rec/
 * function/handle 一律 panic "use is"；其它混搭返回 0。NaN 按 IEEE。 */
NbVal nb_eq(NbVal a, NbVal b) {
    if (nbx_is_ref(a.tag) || nbx_is_ref(b.tag)) nb_panic_msg("use is");
    if (a.tag == NB_TAG_INT && b.tag == NB_TAG_INT) return nb_int(a.u.i == b.u.i);
    if (nbx_is_num(a) && nbx_is_num(b))
        return nb_int(nbx_as_double(a) == nbx_as_double(b));
    if (a.tag == NB_TAG_STR && b.tag == NB_TAG_STR) {
        NbStr *sa = (NbStr *)a.u.p;
        NbStr *sb = (NbStr *)b.u.p;
        if (sa->len != sb->len) return nb_int(0);
        if (sa->len == 0) return nb_int(1);
        return nb_int(memcmp(sa->bytes, sb->bytes, (size_t)sa->len) == 0);
    }
    if (a.tag == NB_TAG_NULL && b.tag == NB_TAG_NULL) return nb_int(1);
    return nb_int(0);
}

/* !=：nb_eq 取反（panic 语义一致）。 */
NbVal nb_ne(NbVal a, NbVal b) {
    NbVal r = nb_eq(a, b);
    return nb_int(r.u.i == 0 ? 1 : 0);
}

/* is：只接受 arr/rec/function/handle/null；值类型出现即 panic
 * "is needs reference values"。null 只与 null 同一。 */
NbVal nb_is(NbVal a, NbVal b) {
    if (!nbx_is_ref(a.tag) && a.tag != NB_TAG_NULL)
        nb_panic_msg("is needs reference values");
    if (!nbx_is_ref(b.tag) && b.tag != NB_TAG_NULL)
        nb_panic_msg("is needs reference values");
    if (a.tag == NB_TAG_NULL || b.tag == NB_TAG_NULL)
        return nb_int(a.tag == b.tag);
    return nb_int(a.u.p == b.u.p);
}

/* in：右侧必须是 arr，用 == 语义逐个比；否则 panic。 */
NbVal nb_in(NbVal a, NbVal b) {
    NbArr *arr;
    int64_t i;

    if (b.tag != NB_TAG_ARR)
        nb_panic_fmt("in: want arr, got %s", nbx_tag_name(b.tag));
    arr = (NbArr *)b.u.p;
    for (i = 0; i < arr->len; i++) {
        NbVal eq = nb_eq(arr->items[i], a);
        if (eq.u.i != 0) return nb_int(1);
    }
    return nb_int(0);
}

/* -------------------------------------------------------------- *
 * 7. 作用域与槽位
 * -------------------------------------------------------------- */

/* frozen 区的大小：前 n 字节是只读标志，按指针大小向上对齐后再放 n 个
 * 名字指针。槽位一旦初始化，u.p 已经是值而不是名字，所以 "immutable: x"
 * 只能从这张名字表里取名字。表跟 frozen 走同一次分配，不额外 malloc。 */
static size_t nbx_frozen_region_size(int64_t n) {
    size_t bytes;
    size_t pad;

    if ((uint64_t)n > (uint64_t)(SIZE_MAX / (sizeof(NbStr *) + 1))) nbx_oom();
    bytes = (size_t)n;
    pad = (sizeof(NbStr *) - (bytes % sizeof(NbStr *))) % sizeof(NbStr *);
    return bytes + pad + (size_t)n * sizeof(NbStr *);
}

/* 名字指针表的位置（frozen 区里 n 字节标志之后）。 */
static NbStr **nbx_names(NScope *s) {
    size_t bytes = (size_t)s->n;
    size_t pad = (sizeof(NbStr *) - (bytes % sizeof(NbStr *))) % sizeof(NbStr *);
    return (NbStr **)(void *)(s->frozen + bytes + pad);
}

/* 取槽位名字：未初始化时名字就在 u.p；已初始化时查名字表。 */
static NbStr *nbx_slot_name(NScope *s, int64_t idx) {
    if (s->slots[idx].tag == NB_TAG_UNINIT) return (NbStr *)s->slots[idx].u.p;
    return nbx_names(s)[idx];
}

/* 新建作用域：NScope + slots[n] + frozen[n]（及其后的名字表）；
 * 槽位未初始化（tag -1）。 */
NScope *nb_scope_new(NScope *parent, int64_t n) {
    NScope *s;
    NbStr **names;
    int64_t i;

    if (n < 0) nb_panic_fmt("scope: negative slot count: %lld", (long long)n);
    s = (NScope *)nbx_arena_alloc(sizeof(NScope));
    s->parent = parent;
    s->n = n;
    s->slots = (n > 0) ? (NbVal *)nbx_alloc_mul(n, sizeof(NbVal)) : NULL;
    s->frozen = (n > 0) ? (uint8_t *)nbx_arena_alloc(nbx_frozen_region_size(n)) : NULL;
    names = (n > 0) ? nbx_names(s) : NULL;
    for (i = 0; i < n; i++) {
        s->slots[i].tag = NB_TAG_UNINIT;
        s->slots[i].u.p = NULL;
        s->frozen[i] = 0;
        names[i] = NULL;
    }
    return s;
}

/* 从 s 沿 parent 走 depth 步；depth 由编译期算好。 */
static NScope *nbx_scope_at(NScope *s, int64_t depth) {
    while (depth > 0) {
        if (s == NULL) nb_panic_msg("scope: null parent");
        s = s->parent;
        depth--;
    }
    if (s == NULL) nb_panic_msg("scope: null");
    return s;
}

/* 槽位号边界检查。 */
static void nbx_slot_index(NScope *s, int64_t idx) {
    if (idx < 0 || idx >= s->n)
        nb_panic_fmt("slot: index out of range: %lld", (long long)idx);
}

/* 用槽位名字（NbStr）造 "uninitialized: name" / "immutable: name"。 */
static void nbx_panic_slot_name(const char *what, NbStr *name) {
    if (name != NULL && name->bytes != NULL && name->len > 0) {
        int64_t n = name->len < 200 ? name->len : 200;
        nb_panic_fmt("%s: %.*s", what, (int)n, name->bytes);
    }
    nb_panic_fmt("%s: (unnamed)", what);
}

/* 建立槽位：tag=-1，名字放 arena 的 NbStr（同时记进名字表），frozen 写入。 */
void nb_slot_def(NScope *s, int64_t idx, const char *name, int64_t frozen) {
    NbVal nameval;

    if (s == NULL) nb_panic_msg("slot_def: null scope");
    nbx_slot_index(s, idx);
    if (name == NULL) nb_panic_msg("slot_def: null name");
    nameval = nb_str(name, (int64_t)strlen(name));
    s->slots[idx].tag = NB_TAG_UNINIT;
    s->slots[idx].u.p = nameval.u.p;
    nbx_names(s)[idx] = (NbStr *)nameval.u.p;
    s->frozen[idx] = frozen != 0 ? 1 : 0;
}

/* 读槽位：沿链走 depth 步；未初始化时 panic "uninitialized: name"。 */
NbVal nb_slot_get(NScope *s, int64_t depth, int64_t idx) {
    NbVal slot;

    s = nbx_scope_at(s, depth);
    nbx_slot_index(s, idx);
    slot = s->slots[idx];
    if (slot.tag == NB_TAG_UNINIT)
        nbx_panic_slot_name("uninitialized", (NbStr *)slot.u.p);
    return slot;
}

/* 写槽位：未初始化时不做只读检查（首次赋值合法）；
 * 已初始化且 frozen 时 panic "immutable: name"。 */
void nb_slot_set(NScope *s, int64_t depth, int64_t idx, NbVal v) {
    s = nbx_scope_at(s, depth);
    nbx_slot_index(s, idx);
    if (s->slots[idx].tag != NB_TAG_UNINIT && s->frozen[idx] != 0)
        nbx_panic_slot_name("immutable", nbx_slot_name(s, idx));
    s->slots[idx] = v;
}

/* -------------------------------------------------------------- *
 * 8. 闭包与调用
 * -------------------------------------------------------------- */

/* 生成的 C 里函数的统一签名。 */
typedef NbVal (*NbxCode)(NScope *env, NbVal *argv, int64_t argc);

/* 建闭包：code + env + arity；arity == -1 表示变长（FFI rest 用）。 */
NbVal nb_closure_new(void *code, NScope *env, int64_t arity) {
    NbClosure *c;
    NbVal v;

    if (code == NULL) nb_panic_msg("function: null code");
    if (arity < -1) nb_panic_fmt("function: bad arity: %lld", (long long)arity);
    c = (NbClosure *)nbx_arena_alloc(sizeof(NbClosure));
    c->code = code;
    c->env = env;
    c->arity = arity;
    v.tag = NB_TAG_FUNCTION;
    v.u.p = c;
    return v;
}

/* 调用：非 function panic "not a function"；固定 arity 检查个数；
 * arity == -1 跳过个数检查（下限由 glue 自己检查）。 */
NbVal nb_call(NbVal f, NbVal *argv, int64_t argc) {
    NbClosure *c;

    if (f.tag != NB_TAG_FUNCTION) nb_panic_msg("not a function");
    c = (NbClosure *)f.u.p;
    if (c == NULL || c->code == NULL) nb_panic_msg("not a function");
    if (argc < 0) nb_panic_msg("arity: negative argument count");
    if (c->arity >= 0 && argc != c->arity) nb_panic_arity(c->arity, argc);
    return ((NbxCode)c->code)(c->env, argv, argc);
}

/* 实参个数检查：不符 panic "arity: want want, got got"。 */
void nb_arity(int64_t got, int64_t want) {
    if (got != want) nb_panic_arity(want, got);
}

/* -------------------------------------------------------------- *
 * 9. 数据
 * -------------------------------------------------------------- */

/* 取 rec 负载；tag 错 panic "<who>: want rec, got X"。 */
static NbRec *nbx_rec(NbVal v, const char *who) {
    if (v.tag != NB_TAG_REC)
        nb_panic_fmt("%s: want rec, got %s", who, nbx_tag_name(v.tag));
    return (NbRec *)v.u.p;
}

/* 取 arr 负载；tag 错 panic "<who>: want arr, got X"。 */
static NbArr *nbx_arr(NbVal v, const char *who) {
    if (v.tag != NB_TAG_ARR)
        nb_panic_fmt("%s: want arr, got %s", who, nbx_tag_name(v.tag));
    return (NbArr *)v.u.p;
}

/* 新建记录：字段全为 key=NULL/klen=0/v=null，字段集按构造顺序。 */
NbVal nb_rec_new(int64_t n) {
    NbRec *r;
    NbVal v;
    int64_t i;

    if (n < 0) nb_panic_fmt("record: negative field count: %lld", (long long)n);
    r = (NbRec *)nbx_arena_alloc(sizeof(NbRec));
    r->n = n;
    r->f = (n > 0) ? (NbField *)nbx_alloc_mul(n, sizeof(NbField)) : NULL;
    for (i = 0; i < n; i++) {
        r->f[i].key = NULL;
        r->f[i].klen = 0;
        r->f[i].v = nb_null();
    }
    v.tag = NB_TAG_REC;
    v.u.p = r;
    return v;
}

/* 写字段名（拷贝进 arena）并清空该字段值。 */
void nb_rec_key(NbVal rec, int64_t idx, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "rec_key");
    char *copy;
    int64_t i;

    if (idx < 0 || idx >= r->n)
        nb_panic_fmt("rec_key: index out of range: %lld", (long long)idx);
    if (klen < 0) nb_panic_fmt("rec_key: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("rec_key: null key");
    copy = (char *)nbx_alloc_mul(klen > 0 ? klen : 1, 1);
    for (i = 0; i < klen; i++) copy[i] = key[i];
    r->f[idx].key = copy;
    r->f[idx].klen = klen;
    r->f[idx].v = nb_null();
}

/* 写字段值；idx 由 codegen 保证在范围内。 */
void nb_rec_put(NbVal rec, int64_t idx, NbVal v) {
    NbRec *r = nbx_rec(rec, "rec_put");

    if (idx < 0 || idx >= r->n)
        nb_panic_fmt("rec_put: index out of range: %lld", (long long)idx);
    r->f[idx].v = v;
}

/* 新建数组：元素全 null。 */
NbVal nb_arr_new(int64_t n) {
    NbArr *a;
    NbVal v;
    int64_t i;

    if (n < 0) nb_panic_fmt("array: negative size: %lld", (long long)n);
    a = (NbArr *)nbx_arena_alloc(sizeof(NbArr));
    a->len = n;
    a->items = (n > 0) ? (NbVal *)nbx_alloc_mul(n, sizeof(NbVal)) : NULL;
    for (i = 0; i < n; i++) a->items[i] = nb_null();
    v.tag = NB_TAG_ARR;
    v.u.p = a;
    return v;
}

/* 写数组元素；idx 由 codegen 保证在范围内。 */
void nb_arr_put(NbVal arr, int64_t idx, NbVal v) {
    NbArr *a = nbx_arr(arr, "arr_put");

    if (idx < 0 || idx >= a->len)
        nb_panic_fmt("arr_put: index out of range: %lld", (long long)idx);
    a->items[idx] = v;
}

/* grow(a, n)：长度 n 的新数组，前 a->len 个元素照抄、其余 null；语义是纯函数。
 * n < a->len panic；非 arr panic；n 非 int 由 glue 的 nb_arg_int 拦下
 * （02 §3 数据表把 grow 写成 `value int → value`）。
 * 02 允许实现把元素区在 arena 顶端时原地延长，这里先退回复制——最坏等于旧版。 */
NbVal nb_arr_grow(NbVal arr, NbVal n) {
    NbArr *src = nbx_arr(arr, "grow");
    NbVal out;
    NbArr *dst;
    int64_t new_len = nbx_int_arg(n, "grow");
    int64_t i;

    if (new_len < src->len)
        nb_panic_fmt("grow: cannot shrink %lld to %lld",
                     (long long)src->len, (long long)new_len);
    out = nb_arr_new(new_len);
    dst = (NbArr *)out.u.p;
    for (i = 0; i < src->len; i++) dst->items[i] = src->items[i];
    return out;
}

/* n 个 v 的新数组；n < 0 panic。 */
NbVal nb_filled(NbVal n, NbVal v) {
    NbVal arr;
    NbArr *a;
    int64_t len = nbx_int_arg(n, "filled");
    int64_t i;

    if (len < 0) nb_panic_fmt("filled: negative size: %lld", (long long)len);
    arr = nb_arr_new(len);
    a = (NbArr *)arr.u.p;
    for (i = 0; i < len; i++) a->items[i] = v;
    return arr;
}

/* 下标读取：str 给 0..255 的 int，arr 给元素；越界 panic。
 * 下标必须是 int。 */
NbVal nb_at(NbVal v, NbVal idx) {
    int64_t i;

    if (idx.tag != NB_TAG_INT)
        nb_panic_fmt("at: want int, got %s", nbx_tag_name(idx.tag));
    i = idx.u.i;
    if (v.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)v.u.p;
        if (i < 0 || i >= s->len) nb_panic_msg("index out of range");
        return nb_int((int64_t)(unsigned char)s->bytes[i]);
    }
    if (v.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)v.u.p;
        if (i < 0 || i >= a->len) nb_panic_msg("index out of range");
        return a->items[i];
    }
    nb_panic_fmt("at: want str or arr, got %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* 下标写：仅 arr；越界 panic。 */
void nb_set_at(NbVal v, NbVal idx, NbVal x) {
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
}

/* 在 rec 里按字节找字段；找不到 -1。 */
static int64_t nbx_field_index(NbRec *r, const char *key, int64_t klen) {
    int64_t i;

    for (i = 0; i < r->n; i++) {
        if (r->f[i].klen == klen
            && (klen == 0
                || memcmp(r->f[i].key, key, (size_t)klen) == 0)) {
            return i;
        }
    }
    return -1;
}

/* 没有该字段：panic "no such field: <key>"（键按字节，最多 200 字节）。 */
static void nbx_panic_no_field(const char *key, int64_t klen) {
    int64_t n = klen < 200 ? klen : 200;

    if (key != NULL && n > 0) nb_panic_fmt("no such field: %.*s", (int)n, key);
    nb_panic_msg("no such field:");
}

/* 读字段；键必须存在，否则 panic。 */
NbVal nb_field(NbVal rec, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "field");
    int64_t i;

    if (klen < 0) nb_panic_fmt("field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("field: null key");
    i = nbx_field_index(r, key, klen);
    if (i < 0) nbx_panic_no_field(key, klen);
    return r->f[i].v;
}

/* 写字段：只改已有字段（字段集在构造时固定），键不存在 panic。 */
void nb_set_field(NbVal rec, const char *key, int64_t klen, NbVal v) {
    NbRec *r = nbx_rec(rec, "set_field");
    int64_t i;

    if (klen < 0) nb_panic_fmt("set_field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("set_field: null key");
    i = nbx_field_index(r, key, klen);
    if (i < 0) nbx_panic_no_field(key, klen);
    r->f[i].v = v;
}

/* has_field：0/1。 */
NbVal nb_has_field(NbVal rec, const char *key, int64_t klen) {
    NbRec *r = nbx_rec(rec, "has_field");

    if (klen < 0) nb_panic_fmt("has_field: negative key length: %lld", (long long)klen);
    if (klen > 0 && key == NULL) nb_panic_msg("has_field: null key");
    return nb_int(nbx_field_index(r, key, klen) >= 0 ? 1 : 0);
}

/* keys：字段名数组，保持插入序。 */
NbVal nb_keys(NbVal rec) {
    NbRec *r = nbx_rec(rec, "keys");
    NbVal out = nb_arr_new(r->n);
    int64_t i;

    for (i = 0; i < r->n; i++)
        nb_arr_put(out, i, nb_str(r->f[i].key, r->f[i].klen));
    return out;
}

/* len：str 字节数 / arr 元素数 / rec 字段数；其它类型 panic。 */
NbVal nb_len(NbVal v) {
    switch (v.tag) {
    case NB_TAG_STR: return nb_int(((NbStr *)v.u.p)->len);
    case NB_TAG_ARR: return nb_int(((NbArr *)v.u.p)->len);
    case NB_TAG_REC: return nb_int(((NbRec *)v.u.p)->n);
    default:
        nb_panic_fmt("len: want str, arr or rec, got %s", nbx_tag_name(v.tag));
        return nb_null();
    }
}

/* slice：半开区间 [from, to)；str 借原字节，arr 拷元素。
 * 负数 / from > to / 越界 panic。 */
NbVal nb_slice(NbVal v, NbVal from, NbVal to) {
    int64_t a;
    int64_t b;

    if (from.tag != NB_TAG_INT)
        nb_panic_fmt("slice: want int, got %s", nbx_tag_name(from.tag));
    if (to.tag != NB_TAG_INT)
        nb_panic_fmt("slice: want int, got %s", nbx_tag_name(to.tag));
    a = from.u.i;
    b = to.u.i;

    if (v.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)v.u.p;
        if (a < 0 || b < a || b > s->len) nb_panic_msg("slice: out of range");
        if (b == a) return nb_str(NULL, 0);
        return nb_str(s->bytes != NULL ? s->bytes + a : NULL, b - a);
    }
    if (v.tag == NB_TAG_ARR) {
        NbArr *src = (NbArr *)v.u.p;
        NbVal out;
        NbArr *dst;
        int64_t i;

        if (a < 0 || b < a || b > src->len) nb_panic_msg("slice: out of range");
        out = nb_arr_new(b - a);
        dst = (NbArr *)out.u.p;
        for (i = 0; i < b - a; i++) dst->items[i] = src->items[a + i];
        return out;
    }
    nb_panic_fmt("slice: want str or arr, got %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* -------------------------------------------------------------- *
 * 10. 迭代与 match
 * -------------------------------------------------------------- */

/* for 的迭代长度：arr/str，返回 int 值（09 §5.8 存进 NbVal 临时变量）。
 * 其它类型 panic。 */
NbVal nb_iter_len(NbVal v) {
    if (v.tag == NB_TAG_ARR) return nb_int(((NbArr *)v.u.p)->len);
    if (v.tag == NB_TAG_STR) return nb_int(((NbStr *)v.u.p)->len);
    nb_panic_fmt("for: cannot iterate %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* for 的迭代取值：arr 给元素、str 给 int 字节；越界 panic。 */
NbVal nb_iter_at(NbVal v, NbVal idx) {
    int64_t i;

    if (idx.tag != NB_TAG_INT)
        nb_panic_fmt("for: want int index, got %s", nbx_tag_name(idx.tag));
    i = idx.u.i;
    if (v.tag == NB_TAG_ARR) {
        NbArr *a = (NbArr *)v.u.p;
        if (i < 0 || i >= a->len) nb_panic_msg("index out of range");
        return a->items[i];
    }
    if (v.tag == NB_TAG_STR) {
        NbStr *s = (NbStr *)v.u.p;
        if (i < 0 || i >= s->len) nb_panic_msg("index out of range");
        return nb_int((int64_t)(unsigned char)s->bytes[i]);
    }
    nb_panic_fmt("for: cannot iterate %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* match INT：先比 tag 再比 int。 */
int64_t nb_match_int(NbVal v, int64_t lit) {
    return (v.tag == NB_TAG_INT && v.u.i == lit) ? 1 : 0;
}

/* match FLOAT：IEEE 相等；-0.0 命中 0.0，NaN 永不命中。 */
int64_t nb_match_float(NbVal v, double lit) {
    return (v.tag == NB_TAG_FLOAT && v.u.f == lit) ? 1 : 0;
}

/* match STR：先比 tag，再比长度与字节。 */
int64_t nb_match_str(NbVal v, const char *bytes, int64_t len) {
    NbStr *s;

    if (v.tag != NB_TAG_STR) return 0;
    s = (NbStr *)v.u.p;
    if (s->len != len) return 0;
    if (len <= 0) return 1;
    if (bytes == NULL || s->bytes == NULL) return 0;
    return memcmp(s->bytes, bytes, (size_t)len) == 0 ? 1 : 0;
}

/* match null。 */
int64_t nb_match_null(NbVal v) {
    return v.tag == NB_TAG_NULL ? 1 : 0;
}

/* -------------------------------------------------------------- *
 * 11. 字符串/数字原语
 * -------------------------------------------------------------- */

/* join：元素必须都是 str；一次分配拼完。sep 走 value 角色，由这里查类型。 */
NbVal nb_join(NbVal arr, NbVal sepv) {
    NbArr *a;
    NbStr *seps;
    const char *sep;
    int64_t seplen;
    int64_t total = 0;
    int64_t i;
    char *buf;
    char *p;

    if (arr.tag != NB_TAG_ARR)
        nb_panic_fmt("join: want arr, got %s", nbx_tag_name(arr.tag));
    seps = nbx_str_arg(sepv, "join");
    sep = seps->bytes;
    seplen = seps->len;

    a = (NbArr *)arr.u.p;
    for (i = 0; i < a->len; i++) {
        NbStr *s;
        if (a->items[i].tag != NB_TAG_STR)
            nb_panic_fmt("join: want str element, got %s",
                         nbx_tag_name(a->items[i].tag));
        s = (NbStr *)a->items[i].u.p;
        if (s->len > INT64_MAX - total) nbx_oom();
        total += s->len;
        if (i + 1 < a->len) {
            if (seplen > INT64_MAX - total) nbx_oom();
            total += seplen;
        }
    }

    buf = (char *)nbx_alloc_mul(total > 0 ? total : 1, 1);
    p = buf;
    for (i = 0; i < a->len; i++) {
        NbStr *s = (NbStr *)a->items[i].u.p;
        if (s->len > 0) {
            memcpy(p, s->bytes, (size_t)s->len);
            p += s->len;
        }
        if (i + 1 < a->len && seplen > 0) {
            memcpy(p, sep, (size_t)seplen);
            p += seplen;
        }
    }
    return nb_str(buf, total);
}

/* character：0..255 的一个字节。 */
NbVal nb_character(NbVal nv) {
    char *buf;
    int64_t n = nbx_int_arg(nv, "character");

    if (n < 0 || n > 255) nb_panic_msg("character: want int in 0..255");
    buf = (char *)nbx_arena_alloc(1);
    buf[0] = (char)(unsigned char)n;
    return nb_str(buf, 1);
}

/* parse_float：首尾 trim ASCII 空白后交给 strtod，必须整串消费；
 * 格式不符 panic。临时副本可以 malloc（不是 panic 路径）。 */
NbVal nb_parse_float(NbVal sv) {
    NbStr *str = nbx_str_arg(sv, "parse_float");
    const char *s = str->bytes;
    int64_t len = str->len;
    int64_t begin = 0;
    int64_t end;
    int64_t i;
    char *buf;
    char *stop = NULL;
    double value;

    end = len;
    while (begin < end && nbx_is_space(s[begin])) begin++;
    while (end > begin && nbx_is_space(s[end - 1])) end--;
    if (begin >= end) nb_panic_msg("parse_float: invalid float");

    buf = (char *)malloc((size_t)(end - begin) + 1);
    if (buf == NULL) nbx_oom();
    for (i = begin; i < end; i++) buf[i - begin] = s[i];
    buf[end - begin] = '\0';
    value = strtod(buf, &stop);
    if (stop == buf || stop != buf + (end - begin)) {
        free(buf);
        nb_panic_msg("parse_float: invalid float");
    }
    free(buf);
    return nb_float(value);
}

/* to_string_float：snprintf "%.17g"。 */
NbVal nb_to_string_float(NbVal fv) {
    char buf[64];
    double f = nbx_float_arg(fv, "to_string_float");
    int n = snprintf(buf, sizeof buf, "%.17g", f);

    if (n < 0 || (size_t)n >= sizeof buf)
        nb_panic_msg("to_string_float: format failed");
    return nbx_str_copy(buf, (int64_t)n);
}

/* to_float：int -> double，float 原样；其它类型 panic。 */
NbVal nb_to_float(NbVal v) {
    if (v.tag == NB_TAG_FLOAT) return v;
    if (v.tag == NB_TAG_INT) return nb_float((double)v.u.i);
    nb_panic_fmt("to_float: want int or float, got %s", nbx_tag_name(v.tag));
    return nb_null();
}

/* to_int：float 向零截断；NaN / ±inf / 越界 panic；int 原样。 */
NbVal nb_to_int(NbVal v) {
    double x;

    if (v.tag == NB_TAG_INT) return v;
    if (v.tag != NB_TAG_FLOAT)
        nb_panic_fmt("to_int: want int or float, got %s", nbx_tag_name(v.tag));
    x = v.u.f;
    if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0))
        nb_panic_msg("to_int: float out of int range");
    return nb_int((int64_t)x);
}

/* -------------------------------------------------------------- *
 * 12. 系统原语
 * -------------------------------------------------------------- */

/* 保存的命令行（nb_arguments 用）。 */
static int nbx_argc;
static char **nbx_argv;

/* 路径存在且可读：0/1。 */
NbVal nb_file_exists(NbVal p) {
    char *path = nbx_cstr_arg(p, "file_exists");

    return nb_int(nbx_os_exists(path) ? 1 : 0);
}

/* 一次 read，最多 max 字节；max < 0 panic；返回实际读到的 str，
 * "" 表示 EOF，读失败 panic。缓冲从 arena 拿。 */
NbVal nb_read_fd(NbVal fdv, NbVal maxv) {
    char *buf;
    int64_t n;
    int64_t fd = nbx_int_arg(fdv, "read_fd");
    int64_t max = nbx_int_arg(maxv, "read_fd");

    if (max < 0) nb_panic_fmt("read_fd: negative size: %lld", (long long)max);
    if (max == 0) return nb_str(NULL, 0);
    buf = (char *)nbx_alloc_mul(max, 1);
    n = nbx_os_read(fd, buf, (size_t)max);
    if (n < 0) nb_panic_msg("read_fd: read failed");
    return nb_str(buf, n);
}

/* 全写 fd；任何失败（含 EPIPE）panic "broken pipe"。允许写含 NUL 的字节。 */
void nb_write_fd(NbVal fdv, NbVal sv) {
    NbStr *s = nbx_str_arg(sv, "write_fd");
    int64_t fd = nbx_int_arg(fdv, "write_fd");

    if (!nbx_os_write_all(fd, s->bytes, (size_t)s->len))
        nb_panic_msg("broken pipe");
}

/* open(2)：路径 NUL 副本、flags/mode 原样透传；失败 panic。 */
int64_t nb_open(NbVal pv, NbVal flagsv, NbVal modev) {
    char *path = nbx_cstr_arg(pv, "open");
    int64_t flags = nbx_int_arg(flagsv, "open");
    int64_t mode = nbx_int_arg(modev, "open");
    int64_t fd;

    fd = nbx_os_open(path, flags, mode);
    if (fd < 0) nb_panic_fmt("open: cannot open %s", path);
    return fd;
}

/* close(2)：失败 panic。 */
void nb_close(NbVal fdv) {
    int64_t fd = nbx_int_arg(fdv, "close");

    if (nbx_os_close(fd) != 0) nb_panic_msg("close: failed");
}

/* isatty：0/1。 */
NbVal nb_isatty(NbVal fdv) {
    int64_t fd = nbx_int_arg(fdv, "isatty");

    return nb_int(nbx_os_isatty(fd) ? 1 : 0);
}

/* 环境变量：不存在给 null，存在则拷进 arena（值可能被外部改，不借用）。 */
NbVal nb_environment(NbVal p) {
    char *name = nbx_cstr_arg(p, "environment");
    char *value;

    value = getenv(name);
    if (value == NULL) return nb_null();
    return nbx_str_copy(value, (int64_t)strlen(value));
}

/* 命令行实参（不含程序名）。 */
NbVal nb_arguments(void) {
    NbVal arr;
    int64_t n;
    int64_t i;

    n = (int64_t)nbx_argc - 1;
    if (n < 0) n = 0;
    arr = nb_arr_new(n);
    for (i = 0; i < n; i++) {
        const char *arg = nbx_argv[i + 1];
        if (arg == NULL) arg = "";
        nb_arr_put(arr, i, nbx_str_copy(arg, (int64_t)strlen(arg)));
    }
    return arr;
}

/* 退出：_Exit（不跑清理、不 flush）。 */
void nb_exit(NbVal codev) {
    int64_t code = nbx_int_arg(codev, "exit");

    _Exit((int)code);
}

/* type_of：类型名。 */
NbVal nb_type_of(NbVal v) {
    const char *name = "value";

    switch (v.tag) {
    case NB_TAG_INT: name = "int"; break;
    case NB_TAG_STR: name = "str"; break;
    case NB_TAG_ARR: name = "arr"; break;
    case NB_TAG_REC: name = "rec"; break;
    case NB_TAG_FUNCTION: name = "function"; break;
    case NB_TAG_NULL: name = "null"; break;
    case NB_TAG_HANDLE: name = "handle"; break;
    case NB_TAG_FLOAT: name = "float"; break;
    default: name = "value"; break;
    }
    return nb_str(name, (int64_t)strlen(name));
}

/* -------------------------------------------------------------- *
 * 13. FFI glue 辅助（07 §2–§5）
 * -------------------------------------------------------------- */

/* 角色 int：取 int64_t（07 §4：语言 int ↔ C int64_t，不用 long）；tag 错
 * panic "<who>: want int, got X"。 */
int64_t nb_arg_int(NbVal v, const char *who) {
    if (v.tag != NB_TAG_INT) nbx_want_tag(v, "int", who);
    return v.u.i;
}

/* 角色 float：取 double；tag 错 panic。 */
double nb_arg_float(NbVal v, const char *who) {
    if (v.tag != NB_TAG_FLOAT) nbx_want_tag(v, "float", who);
    return v.u.f;
}

/* 角色 str：tag 错 panic；含 \0 panic "embedded nul"；
 * 在 arena 造 NUL 终止副本并把长度写回 *len。 */
const char *nb_arg_str(NbVal v, const char *who, size_t *len) {
    NbStr *s;
    char *buf;
    int64_t i;

    if (v.tag != NB_TAG_STR) nbx_want_tag(v, "str", who);
    if (len == NULL) nb_panic_msg("arg_str: null length pointer");
    s = (NbStr *)v.u.p;
    for (i = 0; i < s->len; i++) {
        if (s->bytes[i] == '\0') nb_panic_msg("embedded nul");
    }
    buf = nbx_cstr_copy(s->bytes, s->len, "arg_str");
    *len = (size_t)s->len;
    return buf;
}

/* 角色 handle 的实参：语言 null 直接给 NULL（07 §2），已关闭 panic。
 * 返回 NULL 表示"传 NULL"；glue 用 h ? h->p : NULL 取值。 */
NbHandle *nb_arg_handle(NbVal v, const char *who) {
    NbHandle *h;

    if (v.tag == NB_TAG_NULL) return NULL;
    if (v.tag != NB_TAG_HANDLE) nbx_want_tag(v, "handle", who);
    h = (NbHandle *)v.u.p;
    if (h == NULL || h->p == NULL) nb_panic_msg("closed handle");
    return h;
}

/* 裸指针 -> handle，不检查 NULL（c_bind_alloc 用；07 §8.1）。 */
NbVal nb_handle_from(void *p) {
    NbHandle *h;
    NbVal v;

    h = (NbHandle *)nbx_arena_alloc(sizeof(NbHandle));
    h->p = p;
    v.tag = NB_TAG_HANDLE;
    v.u.p = h;
    return v;
}

/* arena 分配 n 字节并清零（c_bind_alloc 的 sizeof(T) 走这里；07 §8.1）。 */
void *nb_arena_zero(int64_t n) {
    void *mem;

    if (n < 0) nb_panic_fmt("arena: negative size: %lld", (long long)n);
    mem = nbx_alloc_mul(n > 0 ? n : 1, 1);
    memset(mem, 0, (size_t)(n > 0 ? n : 1));
    return mem;
}

/* NULL -> null，否则造 handle。 */
NbVal nb_handle_or_null(void *p) {
    NbHandle *h;
    NbVal v;

    if (p == NULL) return nb_null();
    h = (NbHandle *)nbx_arena_alloc(sizeof(NbHandle));
    h->p = p;
    v.tag = NB_TAG_HANDLE;
    v.u.p = h;
    return v;
}

/* handle! 返回角色：NULL 视为失败 panic "null handle"。 */
NbVal nb_handle_require(void *p, const char *who) {
    (void)who;
    if (p == NULL) nb_panic_msg("null handle");
    return nb_handle_or_null(p);
}

/* 标量构造器：int。 */
NbVal nb_scalar_int(int64_t v) {
    return nb_int(v);
}

/* 标量构造器：float。 */
NbVal nb_scalar_float(double v) {
    return nb_float(v);
}

/* 标量构造器：str（07 §3）；C 的 NULL 是错误，panic "null str"。 */
NbVal nb_scalar_str(const char *s) {
    if (s == NULL) nb_panic_msg("null str");
    return nbx_str_copy(s, (int64_t)strlen(s));
}

/* out_bytes 缓冲：cap 字节，cap < 0 panic，至少 1 字节。 */
char *nb_bytes_alloc(int64_t cap) {
    if (cap < 0)
        nb_panic_fmt("bytes: negative capacity: %lld", (long long)cap);
    return (char *)nbx_alloc_mul(cap > 0 ? cap : 1, 1);
}

/* 借用 arena 缓冲造 str（out_bytes/bytes 返回角色用）。 */
NbVal nb_str_take(char *bytes, int64_t len) {
    if (len < 0) nb_panic_fmt("str: negative length: %lld", (long long)len);
    if (len > 0 && bytes == NULL) nb_panic_msg("str: null data");
    return nb_str(bytes, len);
}

/* -------------------------------------------------------------- *
 * 14. 启动
 * -------------------------------------------------------------- */

/* 保存 argv；Windows 把标准流设二进制；POSIX 忽略 SIGPIPE；
 * nb_here 清零（静态区本来就是 0，这里再显式写一遍）。 */
void nb_startup(int argc, char **argv) {
    nb_here.file = 0;
    nb_here.line = 0;
    nb_here.col = 0;
    nbx_argc = argc;
    nbx_argv = argv;
#if defined(_WIN32)
    (void)_setmode(0, _O_BINARY);
    (void)_setmode(1, _O_BINARY);
    (void)_setmode(2, _O_BINARY);
#else
    (void)signal(SIGPIPE, SIG_IGN);
#endif
}
