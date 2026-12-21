/* ==================================================================
 * nbrt_io.c - 系统原语：文件、终端、环境变量、命令行、退出
 * ==================================================================
 *
 * 全部是薄封装：失败一律 panic（01 §9.5 的消息契约），成功返回语言值。
 * 不缓冲写：nb_write_fd 直接 write(2)，省掉两份实现缓冲策略不同带来的
 * diff（09 §7）。平台差异在 nbrt_core.c 的 nbx_os_* 里。
 * ================================================================== */

#include "nbrt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* -------------------------------------------------------------- *
 * 12. 系统原语
 * -------------------------------------------------------------- */

/* 保存的命令行（nb_arguments 用）。 */
int nbx_argc;
char **nbx_argv;

/* 路径存在且可读：0/1。 */
NbVal nb_file_exists(NbVal p) {
    char *path = nbx_cstr_arg(p, "file_exists");

    return nb_int(nbx_os_exists(path) ? 1 : 0);
}

/* 删除路径：成功 1，失败 0。 */
NbVal nb_file_remove(NbVal p) {
    char *path = nbx_cstr_arg(p, "remove_file");

    return nb_int(remove(path) == 0 ? 1 : 0);
}

/* 文件字节大小；打不开返回 -1。 */
NbVal nb_file_size(NbVal p) {
    char *path = nbx_cstr_arg(p, "file_size");
    FILE *f = fopen(path, "rb");
    long n;
    if (!f) return nb_int(-1);
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return nb_int(-1); }
    n = ftell(f);
    fclose(f);
    return nb_int(n < 0 ? -1 : (int64_t)n);
}

/* 重命名路径：成功 1，失败 0。 */
NbVal nb_file_rename(NbVal srcv, NbVal dstv) {
    char *src = nbx_cstr_arg(srcv, "rename_file");
    char *dst = nbx_cstr_arg(dstv, "rename_file");

    return nb_int(rename(src, dst) == 0 ? 1 : 0);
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

/* 可执行文件路径：尽量给绝对路径，失败退回 argv[0]。 */
NbVal nb_executable_path(void) {
    char buf[4096];
    const char *raw = (nbx_argc > 0 && nbx_argv != NULL && nbx_argv[0] != NULL)
        ? nbx_argv[0] : "";
    buf[0] = '\0';
#if defined(_WIN32)
    if (raw[0] != '\0' && _fullpath(buf, raw, sizeof buf) == NULL) buf[0] = '\0';
#else
    if (raw[0] != '\0' && realpath(raw, buf) == NULL) buf[0] = '\0';
#endif
    if (buf[0] == '\0') {
        size_t n = strlen(raw);
        if (n >= sizeof buf) n = sizeof buf - 1;
        memcpy(buf, raw, n);
        buf[n] = '\0';
    }
    return nbx_str_copy(buf, (int64_t)strlen(buf));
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
