import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';

const data = execFileSync('./verify', ['--streams'], { maxBuffer: 4 << 20 });
let offset = 0, count = 0;
const blocks = new Set();
while (offset < data.length) {
  const packed = data.readUInt32LE(offset), raw = data.readUInt32LE(offset + 4);
  offset += 8;
  const input = data.subarray(offset, offset + packed);
  blocks.add((input[0] >> 1) & 3);
  offset += packed;
  const src = data.subarray(offset, offset + raw);
  offset += raw;
  const stream = new Blob([input]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
  const out = new Uint8Array(await new Response(stream).arrayBuffer());
  assert.equal(out.length, raw);
  for (let i = 0; i < raw; i += 4) {
    assert(out[i] === src[i + 2] && out[i + 1] === src[i + 1] && out[i + 2] === src[i] && out[i + 3] === 255);
  }
  count++;
}
assert.equal(offset, data.length);
assert.equal(count, 4);
assert.deepEqual(blocks, new Set([0, 1, 2]));
console.log(`Node ${process.version} DecompressionStream('deflate-raw'): ${count} exact, all three block types`);
