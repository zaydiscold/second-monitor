// Several screens at once, one of them on a slow computer that needs 40 ms per
// picture. It must not slow down the others, nor fall behind by a queue.
//   node tools/many.mjs [PATH OF smbench]
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
process.env.NODE_TLS_REJECT_UNAUTHORIZED = '0'; process.removeAllListeners('warning'); process.on('warning', () => {});
const sleep = ms => new Promise(r => setTimeout(r, ms));
let bad = 0;
const check = (name, ok, more = '') => { console.log(ok ? 'ok  ' : 'FAIL', name, more); if (!ok) bad++; };

async function run(works, seconds = 7) {
  const dir = mkdtempSync(join(tmpdir(), 'smmany-')), port = 26000 + Math.floor(Math.random() * 1000);
  const engine = spawn(process.argv[2] ?? new URL('../.build/release/smbench', import.meta.url).pathname, [port, dir, 0, 0, 60, 'video', seconds, 'many'].map(String));
  let out = ''; engine.stdout.on('data', d => out += d); engine.stderr.on('data', d => out += d);
  const gone = new Promise(r => engine.on('exit', r));
  while (!out.includes('listening')) await sleep(30);
  await sleep(300);
  const all = works.map((work, i) => {
    const s = new WebSocket(`wss://127.0.0.1:${port}/ws`, { headers: { Origin: `https://127.0.0.1:${port}` } }), c = { msgs: [], from: 0, n: 0 };
    s.binaryType = 'arraybuffer';
    let free = 0;   // when the decoder is done with what it has
    s.onopen = () => s.send(JSON.stringify({ t: 'hello', name: `Screen ${i + 1}`, screen: i + 1, w: 1920, h: 1080, dpr: 1, hz: 60, video: true }));
    s.onmessage = async e => {
      const got = performance.now();
      if (typeof e.data === 'string') { const m = JSON.parse(e.data); c.msgs.push(m); if (m.t === 'hb') s.send(JSON.stringify({ t: 'hb', s: m.s, c: performance.now() })); return; }
      const v = new DataView(e.data), video = v.getUint8(0) === 1;
      if (v.getUint8(0) > 2) return;
      if (work) { free = Math.max(free, got) + work; await sleep(free - got); }
      if (video) { c.from ||= got; c.n++; }
      if (s.readyState === 1) s.send(JSON.stringify({ t: 'ack', id: v.getUint32(4, true), got, v: video, at: performance.now() }));
    };
    return c;
  });
  await gone; rmSync(dir, { recursive: true, force: true });
  return { all, out, delays: [...out.matchAll(/SCREEN (\d+) updates=(\d+) p50=(-?\d+) p95=(-?\d+)/g)].map(m => ({ rate: Math.round(m[2] / (seconds - 2)), p50: +m[3], p95: +m[4] })) };
}
const show = d => `${d.rate} pictures/s, ${d.p50} ms behind (slow ones ${d.p95})`;
if (process.env.WORKS) { console.log(process.env.WORKS, (await run(JSON.parse(process.env.WORKS))).delays.map(show).join(' | ')); process.exit(0); }
const { delays: base } = await run([0, 0, 0]);   // the same with three fast ones
const { all, delays: d, out } = await run([0, 40, 0]);
check('three screens at once', d.length === 3 && all.every(c => c.msgs.some(m => m.t === 'screen') && !c.msgs.some(m => m.t === 'replaced')), out.slice(0, 300).replace(/\n/g, ' | '));
if (d.length === 3) {
  check('a slow one does not slow down the others', Math.min(d[0].rate, d[2].rate) >= base[0].rate * .75 && d[0].p50 < base[0].p50 + 10, `${show(d[0])}; with three fast ones: ${show(base[0])}`);
  check('the slow one keeps its own pace', d[1].rate >= 13, show(d[1]));
  check('and has no queue in front of it', d[1].p50 < 120, show(d[1]));
}
process.exit(bad ? 1 : 0);
