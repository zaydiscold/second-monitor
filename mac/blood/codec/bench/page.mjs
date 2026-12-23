// node page.mjs [-r ROUNDS] MESSAGES_DIR SEQUENCES_DIR
// Decodes what play -m wrote with wasm/codec.wasm, compares every pixel with the
// recorded pictures, and prints processor time per update. Best of the rounds.
import { readFileSync, readdirSync, openSync, readSync, closeSync } from "node:fs";
const args = process.argv.slice(2); let rounds = 5; if (args[0] === "-r") { rounds = +args[1]; args.splice(0, 2); }
const [messages, sequences] = args, wasm = new WebAssembly.Module(readFileSync(new URL("../wasm/codec.wasm", import.meta.url)));
console.log("sequence        decode    p95    max  (ms in wasm)");
for (const name of readdirSync(messages).filter((n) => n.endsWith(".msgs")).sort()) {
  const all = readFileSync(`${messages}/${name}`), at = new DataView(all.buffer, all.byteOffset), w = at.getUint32(4, true), h = at.getUint32(8, true), list = [];
  for (let i = 16; i < all.length;) { const n = at.getUint32(i, true); list.push(all.subarray(i + 4, i + 4 + n)); i += 4 + n; }
  const best = list.map(() => Infinity);
  for (let r = 0; r < rounds; r++) {
    const x = new WebAssembly.Instance(wasm, {}).exports; x.__wasm_call_ctors?.();
    const words = (w + 3) * (h + 1), most = Math.ceil(w / 64) * Math.ceil(h / 64) * 4, key = x.codec_new(w, h), size = Math.max(...list.map((m) => m.length));
    const pic = x.blood_alloc(words * 4, 16) >>> 0, rects = x.blood_alloc(most * 4, 16) >>> 0, msg = x.blood_alloc(size, 16) >>> 0;
    if (!key || !pic || !rects || !msg) throw Error("no memory");
    const f = r ? 0 : openSync(`${sequences}/${name.replace(".msgs", ".seq")}`), cur = r ? 0 : new Uint32Array(w * h); let pos = 16;
    const take = (n, to = Buffer.allocUnsafe(n)) => { readSync(f, to, 0, n, pos); pos += n; return to; };
    for (let i = 0; i < list.length; i++) {
      new Uint8Array(x.memory.buffer, msg, size).set(list[i]);
      const t = process.hrtime.bigint(), n = x.codec_decode(key, msg, list[i].length, pic, words, rects, most), ms = Number(process.hrtime.bigint() - t) / 1e6;
      if (n < 0) throw Error(`${name}: message ${i} refused`);
      best[i] = Math.min(best[i], ms);
      if (r) continue;
      const k = take(4).readUInt32LE();
      for (let j = 0; j < k; j++) { const p = take(4), sx = p.readUInt16LE(0) * 64, sy = p.readUInt16LE(2) * 64, sw = Math.min(64, w - sx), sh = Math.min(64, h - sy), px = new Uint32Array(sw * sh); take(sw * sh * 4, new Uint8Array(px.buffer)); for (let y = 0; y < sh; y++) cur.set(px.subarray(y * sw, y * sw + sw), (sy + y) * w + sx); }
      const got = new Uint32Array(x.memory.buffer, pic, words);
      for (let y = 0; y < h; y++) for (let q = 0; q < w; q++) { const v = cur[y * w + q], c = ((v >>> 16 & 255) | (v & 0xff00) | (v & 255) << 16 | 0xff000000) >>> 0; if (got[(y + 1) * (w + 3) + 2 + q] !== c) throw Error(`${name}: message ${i} differs at ${q},${y}`); }
    }
    if (f) closeSync(f);
  }
  const s = best.slice(1).sort((a, b) => a - b), p = (q) => s[Math.floor((s.length - 1) * q)].toFixed(3).padStart(6);
  console.log(name.replace(".msgs", "").padEnd(15), p(.5), p(.95), p(1));
}
