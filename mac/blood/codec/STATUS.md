# Screen codec: status

**Usable since 22 December 2026, 15:40, second version since 18:00.** Both ends work, tests pass, the interface below stays.
The bytes inside a message may still change while it is being improved, so always build
both ends from the same state (`./build.sh` does).

## Build

    ./build.sh        # native/codec.dylib + native/codec.h, wasm/codec.wasm
    blood test core   # round trips, sizes, movement, refusal, damage, no allocation

## Encoder (native)

    uint64_t key = codec_encoder_new(w, h);        // 0 if w or h is 0 or over 4096
    size_t n = codec_encode(key, bgra, bgra_len, stride, rects, rects_len, limit, out, out_len);
    codec_encoder_reset(key);                      // next message starts from nothing
    codec_encoder_drop(key);

- `bgra` is the whole picture (pixel 0,0 first), `stride` in bytes, alpha ignored.
- `rects` is x, y, width, height as `uint32_t`, `rects_len` counts the numbers (4 for each).
  Every 64 pixel square they touch is sent, so grid rectangles are sent exactly.
- Returns the message length. **0 means over `limit`** (or `out` too small): the reference is
  what it was before, simply go on with the next picture.
- After a new key or a reset the next message must hold the whole picture. Squares that were
  never sent are black at the other end.
- No allocation after `new`. One thread at a time per key.

## Decoder (wasm; the same calls exist native, with 64 bit sizes)

    const x = instance.exports; x.__wasm_call_ctors?.();
    const key = x.codec_new(w, h), words = (w + 3) * (h + 1), most = Math.ceil(w / 64) * Math.ceil(h / 64) * 4;
    const pic = x.blood_alloc(words * 4, 16) >>> 0, rects = x.blood_alloc(most * 4, 16) >>> 0;
    const msg = x.blood_alloc(LARGEST_MESSAGE, 16) >>> 0;       // allocate everything first
    const image = new ImageData(new Uint8ClampedArray(x.memory.buffer, pic, words * 4), w + 3, h + 1);
    const list = new Uint32Array(x.memory.buffer, rects, most);
    // per message
    new Uint8Array(x.memory.buffer, msg).set(bytes);
    const n = x.codec_decode(key, msg, bytes.length, pic, words, rects, most);
    if (n < 0) askForReset();
    for (let i = 0; i < n * 4; i += 4)
      ctx.putImageData(image, -2, -1, list[i] + 2, list[i + 1] + 1, list[i + 2], list[i + 3]);

- `key` is a BigInt. Decoding never allocates, so the views stay valid once all `blood_alloc` calls are done.
- The picture has black edges (two pixels left, one right, one row on top), hence the `-2, -1`.
- `n < 0`: damaged. Everything is refused until the first message after `codec_encoder_reset`.
- All listed squares are in the rectangles, changed or not, so they can cover video.
