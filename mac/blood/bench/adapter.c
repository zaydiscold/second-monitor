// Keep one warmed Blood workspace per level and calling thread.
#include "stdbench.h"
#include <pthread.h>
static pthread_once_t once = PTHREAD_ONCE_INIT;
static pthread_key_t key;
static void drop(void *p) { bench_drop((uintptr_t)p); }
static void init(void) { if (pthread_key_create(&key, drop)) __builtin_trap(); }
uint64_t sm_pack(const uint8_t *src, size_t n, uint64_t stride, uint64_t w, uint64_t h,
                 uint8_t *scratch, size_t sn, uint8_t *out, size_t cap) {
    pthread_once(&once, init);
    uintptr_t k = (uintptr_t)pthread_getspecific(key);
    if (!k) {
        k = bench_new();
        if (!k || pthread_setspecific(key, (void *)k)) return 0;
    }
    return bench_pack(src, n, stride, w, h, scratch, sn, out, cap, k, LEVEL);
}
