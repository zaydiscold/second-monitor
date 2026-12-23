// The tile packer written in Blood (blood/tiles). Returns the packed size, or 0
// when it did not fit or something was wrong, and never crashes the app.
#include <stddef.h>
#include <stdint.h>

uint64_t sm_pack(const uint8_t *src, size_t src_len, uint64_t stride, uint64_t w, uint64_t h,
                 uint8_t *scratch, size_t scratch_len, uint8_t *out, size_t out_len);
