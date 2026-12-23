// Exercise the actual C entry wrapper concurrently on GCD worker threads.
#include "tiles.h"
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

enum { JOBS = 8, ITERS = 256, N = 512 * 64 * 4, ROOM = 1 << 20 };
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d: %s\n", __LINE__, #x); abort(); } } while (0)

static void worker(int id, uint64_t *tid, dispatch_semaphore_t ready, dispatch_semaphore_t go) {
    CHECK(!pthread_threadid_np(NULL, tid));
    if (id & 1) CHECK(blood_thread_enter() == 0);
    uint8_t *src = malloc(N), *raw = malloc(N + 1), *out = malloc(N + 256);
    uint8_t *work = malloc(ROOM + JOBS);
    CHECK(src && out && work && raw);
    memset(work, id + 1, ROOM + JOBS);
    for (unsigned i = 0; i < N; i++) src[i] = (i / (13 + id) + i * i + id) >> 3;
    CHECK(sm_pack(src, N, 2048, 512, 64, work + id, ROOM, out, N + 256));
    CHECK(!blood_last_trap_code());
    if (id & 2) {
        CHECK(!sm_pack(NULL, N, 2048, 512, 64, work + id, ROOM, out, N + 256));
    } else {
        CHECK(!sm_pack(src, N - 1, 2048, 512, 64, work + id, ROOM, out, N + 256));
    }
    dispatch_semaphore_signal(ready);
    dispatch_semaphore_wait(go, DISPATCH_TIME_FOREVER);
    CHECK(blood_last_trap_code() == ((id & 2) ? 9 : 0));
    CHECK(blood_cdylib_last_trap() == !!(id & 2));
    if (id & 2) CHECK(strstr(blood_last_trap_msg(), "assertion_failed"));
    for (size_t k = 0; k < ITERS; k++) {
        src[(k * 991 + id) % N] ^= 73;
        size_t n = sm_pack(src, N, 2048, 512, 64, work + id, ROOM, out, N + 256);
        CHECK(n && n <= N + 256 && !blood_last_trap_code() && !blood_cdylib_last_trap());
        z_stream z = {.next_in = out, .avail_in = n, .next_out = raw, .avail_out = N + 1};
        CHECK(inflateInit2(&z, -15) == Z_OK);
        CHECK(inflate(&z, Z_FINISH) == Z_STREAM_END && z.total_out == N && !z.avail_in);
        CHECK(inflateEnd(&z) == Z_OK);
        for (size_t i = 0; i < N; i += 4)
            CHECK(raw[i] == src[i+2] && raw[i+1] == src[i+1] && raw[i+2] == src[i] && raw[i+3] == 255);
    }
    if (id & 1) blood_thread_leave();
    free(src); free(out); free(work); free(raw);
}

int main(void) {
    uint64_t tids[JOBS], *ids = tids;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0), go = dispatch_semaphore_create(0);
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    for (int i = 0; i < JOBS; i++) dispatch_group_async(group, q, ^{ worker(i, ids + i, ready, go); });
    for (int i = 0; i < JOBS; i++)
        CHECK(!dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)));
    for (int i = 0; i < JOBS; i++) for (int j = 0; j < i; j++) CHECK(tids[i] != tids[j]);
    for (int i = 0; i < JOBS; i++) dispatch_semaphore_signal(go);
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    CHECK(!blood_last_trap_code());
    printf("GCD: %d distinct workers, %d explicit enter/leave, %d implicit, %d zlib round trips\n",
           JOBS, JOBS/2, JOBS/2, JOBS * ITERS);
    puts("concurrent trap records: NULL/nonzero -> 0 + code 9, short span -> 0 + code 0, next valid call clears");
    dispatch_release(group); dispatch_release(go); dispatch_release(ready);
}
