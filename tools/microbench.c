/* ==================================================================
 * microbench.c - 单点原语成本（tools/prof.py 的补充，手写小工具）
 * ==================================================================
 *
 * 量化"一次槽位读写 / 一次字段访问 / 一次调用"要多少纳秒，用来判断某个
 * 优化值不值得做。docs/perf-plan.md 里的数字就是它跑的。
 *
 * 用法（Windows 上 .o 在 build/）：
 *   gcc -std=c11 -O2 -I runtime tools/microbench.c \
 *       build/nbrt_*.o -lm -o build/microbench && build/microbench.exe
 * ================================================================== */
#include "nbrt.h"
#include <stdio.h>
#include <time.h>
static double now(void){ struct timespec t; timespec_get(&t, TIME_UTC); return t.tv_sec + t.tv_nsec*1e-9; }
static volatile long sink;
#define BENCH(name, N, ...) do { double t0=now(); for (long k=0;k<(N);k++){ __VA_ARGS__; } double t1=now(); printf("%-38s %6.2f ns\n", name, (t1-t0)*1e9/(N)); } while(0)
const char *const nb_file_names[] = {"micro"};
const int64_t nb_file_count = 1;
static const char *const names2[] = {"a","b"};
static const uint8_t frozen2[] = {0,0};
static const char *const names6[] = {"a","b","c","d","e","f"};
static const uint8_t frozen6[] = {0,0,0,0,0,0};
int main(void){
  long N = 5000000;
  /* 深度 1 / 3 / 6 的槽位链 */
  NScope *s1 = nb_scope_new(NULL, 2, names2, frozen2);
  NScope *s2 = nb_scope_new(s1, 2, names2, frozen2);
  NScope *s3 = nb_scope_new(s2, 2, names2, frozen2);
  NScope *s4 = nb_scope_new(s3, 2, names2, frozen2);
  NScope *s5 = nb_scope_new(s4, 2, names2, frozen2);
  NScope *s6 = nb_scope_new(s5, 2, names2, frozen2);
  nb_slot_set(s1, 0, 0, nb_int(7));
  BENCH("nb_slot_get depth=1", N, { sink += nb_slot_get(s1, 0, 0).u.i; });
  BENCH("nb_slot_get depth=3", N, { sink += nb_slot_get(s3, 2, 0).u.i; });
  BENCH("nb_slot_get depth=6", N, { sink += nb_slot_get(s6, 5, 0).u.i; });
  BENCH("nb_slot_set depth=6", N, { nb_slot_set(s6, 5, 1, nb_int(1)); });
  BENCH("ideal: raw array read", N, { sink += (&s1->slots[0])->u.i; });

  /* 块作用域：v3.36 之后不逃逸的块放在 C 栈上，一次"建作用域"就是
   * 5 个字段赋值 + n 个槽位 memset。一次自举要建 810 万个。 */
  {
    NScope sc;
    NbVal sl2[2], sl4[4], sl8[8];
    static const char *const nm[] = {"a","b","c","d","e","f","g","h"};
    static const uint8_t fz[] = {0,0,0,0,0,0,0,0};
    BENCH("nb_scope_stack n=2", N, { sink += nb_scope_stack(&sc, NULL, sl2, 2, nm, fz) != NULL; });
    BENCH("nb_scope_stack n=4", N, { sink += nb_scope_stack(&sc, NULL, sl4, 4, nm, fz) != NULL; });
    BENCH("nb_scope_stack n=8", N, { sink += nb_scope_stack(&sc, NULL, sl8, 8, nm, fz) != NULL; });
  }

  NbVal rec = nb_rec_new(6);
  for (int i=0;i<6;i++) nb_rec_key(rec, i, names6[i], 1);
  for (int i=0;i<6;i++) nb_rec_put(rec, i, nb_int(i));
  static int64_t cache = -1;
  BENCH("nb_field_c hit (6 fields)", N, { sink += nb_field_c(rec, "f", 1, &cache).u.i; });
  BENCH("nb_field (no cache, hint)", N, { sink += nb_field(rec, "f", 1).u.i; });

  NbVal c = nb_closure_new((void*)(size_t)0x1, NULL, 0);
  BENCH("nb_eq(int,int)", N, { sink += nb_eq(nb_int(1), nb_int(2)).u.i; });
  BENCH("nb_add(int,int)", N, { sink += nb_add(nb_int(1), nb_int(2)).u.i; });
  (void)c;
  return (int)(sink & 0);
}
