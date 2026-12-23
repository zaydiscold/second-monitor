// node duel.mjs ROUNDS OLD.wasm OLD_MESSAGES NEW.wasm NEW_MESSAGES
// Two builds of the page's decoder taking turns, each on the messages of its own encoder
// (written by play -m), all of them or those named in MATCH=a@1,b@1. Time in ms: first picture, then middle, 95th and mean
// of the updates, best of the rounds for each. Exactness is checked by page.mjs.
import { readFileSync, readdirSync } from "node:fs";
const [rounds, ...a] = process.argv.slice(2), side = [0, 1].map((i) => ({ wasm: new WebAssembly.Module(readFileSync(a[i * 2])), dir: a[i * 2 + 1] }));
console.log("old -> new        first           middle          p95             mean");
for (const name of readdirSync(side[1].dir).filter((n) => n.endsWith(".msgs") && (!process.env.MATCH || process.env.MATCH.split(",").includes(n.slice(0, -5)))).sort()) {
  const s = side.map(({ wasm, dir }) => { const all = readFileSync(`${dir}/${name}`), at = new DataView(all.buffer, all.byteOffset), list = []; for (let i = 16; i < all.length;) { const n = at.getUint32(i, true); list.push(all.subarray(i + 4, i + 4 + n)); i += 4 + n; } return { wasm, list, w: at.getUint32(4, true), h: at.getUint32(8, true), best: list.map(() => Infinity) }; });
  for (let r = 0; r < +rounds; r++) for (let z = 0; z < 2; z++) {
    const { wasm, list, w, h, best } = s[z ^ (r & 1)], x = new WebAssembly.Instance(wasm, {}).exports; x.__wasm_call_ctors?.();
    const words = (w + 3) * (h + 1), most = Math.ceil(w / 64) * Math.ceil(h / 64) * 4, key = x.codec_new(w, h), size = Math.max(...list.map((m) => m.length));
    const pic = x.blood_alloc(words * 4, 16) >>> 0, rects = x.blood_alloc(most * 4, 16) >>> 0, msg = x.blood_alloc(size, 16) >>> 0, room = new Uint8Array(x.memory.buffer, msg, size);
    for (let i = 0; i < list.length; i++) { room.set(list[i]); const t0 = process.hrtime.bigint(), n = x.codec_decode(key, msg, list[i].length, pic, words, rects, most), ms = Number(process.hrtime.bigint() - t0) / 1e6; if (n < 0) throw Error(`${name} ${i} refused`); if (ms < best[i]) best[i] = ms; }
  }
  const col = (f) => s.map(({ best }) => f(best).toFixed(3)).join(">").padEnd(15), up = (p) => (b) => { const c = b.slice(1).sort((x, y) => x - y); return c[Math.floor((c.length - 1) * p)]; };
  console.log(name.replace(".msgs", "").padEnd(16), col((b) => b[0]), col(up(.5)), col(up(.95)), col((b) => b.slice(1).reduce((x, y) => x + y, 0) / (b.length - 1)));
}
