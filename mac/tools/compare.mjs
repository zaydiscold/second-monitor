// Two builds of smbench over the same slow network, taking turns (A B B A), in
// a real headless Chrome. For every picture drawn: how long until it was shown.
//   node tools/compare.mjs A B [--net wifi] [--scenes typing,flip,scroll,video] [--runs 4] [--seed 1]
//                          [--seconds 6] [--size 1920x1200] [--log FILE]
//   node tools/compare.mjs --read FILE...     the table for everything logged
// --trips keeps every message in the log: newest picture in it, sent, arrived, shown (ms), bytes, refine, video.
// Delays use the clocks of both programs directly, not the app's own estimate.
// "first" is from the first picture drawn to the first shown; the first second
// is counted apart from the rest. "exact" is how long after a change every
// pixel was exact, where nothing else changed for 300 ms. "unsent" and "unanswered" are what the app had waiting
// in its connection, median/p95/max: see slownet.mjs. Every run ends with a
// check of every pixel.
import { spawn } from 'node:child_process';
import { appendFileSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { loadavg, tmpdir } from 'node:os';
import { join } from 'node:path';
import { gunzipSync } from 'node:zlib';

const flags = process.argv.slice(2), opt = (n, d) => { const i = flags.indexOf(n); return i < 0 ? d : flags[i + 1]; };
const num = (x, d = 0) => x == null || Number.isNaN(x) ? '-' : x.toFixed(d);
const sleep = ms => new Promise(r => setTimeout(r, ms));
const at = (v, q) => v.length ? v[Math.min(v.length - 1, Math.floor(q * v.length))] : NaN, sorted = v => [...v].sort((a, b) => a - b);

export function table(rows) {
  const line = c => console.log(c.map((x, i) => String(x).padStart([7, 7, 7, 4, 7, 7, 7, 7, 6, 8, 8, 6, 12, 14, 7, 7, 6, 10][i])).join(' '));
  line(['net', 'scene', 'build', 'runs', 'median', 'p95', 'p99', 'max', 'first', '1st p95', '1st max', 'exact', 'unsent KB', 'unanswered KB', 'Mbit/s', 'shown/s', 'wrong', 'load']);
  const kinds = [...new Set(rows.map(r => r.net + ' ' + r.scene))];
  for (const k of kinds) for (const name of [...new Set(rows.map(r => r.name))]) {
    const some = rows.filter(r => r.net + ' ' + r.scene === k && r.name === name); if (!some.length) continue;
    const all = sorted(some.flatMap(r => r.late)), early = sorted(some.flatMap(r => r.early)), loads = sorted(some.map(r => r.load)), mean = f => some.reduce((s, r) => s + f(r), 0) / some.length;
    line([...k.split(' '), name, some.length, ...[.5, .95, .99, 1].map(q => num(at(all, q), 1)), num(at(sorted(some.map(r => r.first)), .5)), num(at(early, .95)), num(at(early, 1)), num(at(sorted(some.flatMap(r => r.exact ?? [])), .5)),
      ...[0, 1].map(k => { const q = sorted(some.flatMap(r => (r.queue ?? []).map(x => x[k]))); return [.5, .95, 1].map(p => num(at(q, p) / 1000)).join('/'); }),
      mean(r => r.mbit).toFixed(1), mean(r => r.rate).toFixed(0), some.filter(r => r.wrong).length, `${loads[0].toFixed(0)}-${loads.at(-1).toFixed(0)}`]);
  }
}

async function run(path, scene, net, seed, sec, [W, H]) {
  const dir = mkdtempSync(join(tmpdir(), 'smslow-')), port = 28000 + Math.floor(Math.random() * 1000), cdp = port + 1000, front = port + 2000;
  const engine = spawn(path, [port, dir, W, H, 60, scene, sec, 'trace'].map(String));
  const proxy = spawn(process.execPath, [new URL('slownet.mjs', import.meta.url).pathname, front, port, net, seed].map(String));
  let out = '', ready = ''; engine.stdout.on('data', d => out += d); engine.stderr.on('data', d => out += d); proxy.stdout.on('data', d => ready += d);
  const gone = new Promise(r => engine.on('exit', r));
  const browser = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--remote-debugging-port=${cdp}`, `--user-data-dir=${dir}/chrome`,
    '--no-first-run', '--ignore-certificate-errors', '--hide-scrollbars', 'about:blank'], { stdio: 'ignore' });
  try {
    let list;
    for (let i = 0; i < 200 && !list; i++) { try { list = await (await fetch(`http://127.0.0.1:${cdp}/json`)).json(); } catch { await sleep(50); } }
    for (let i = 0; i < 200 && !(out.includes('listening') && ready); i++) await sleep(30);
    const ws = new WebSocket(list.find(t => t.type === 'page').webSocketDebuggerUrl); await new Promise(r => ws.onopen = r);
    let n = 0; const calls = new Map(), log = [];
    ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id) { calls.get(m.id)(m.result ?? m.error); calls.delete(m.id); }
      if (m.method === 'Runtime.consoleAPICalled') log.push(m.params.args.map(a => a.value).join(' ')); if (m.method === 'Runtime.exceptionThrown') log.push('EXCEPTION ' + m.params.exceptionDetails.exception?.description); };
    const call = (method, params = {}) => new Promise(r => { calls.set(++n, r); ws.send(JSON.stringify({ id: n, method, params })); });
    const js = async x => (await call('Runtime.evaluate', { expression: x, awaitPromise: true, returnByValue: true })).result?.value;
    await call('Runtime.enable'); await call('Page.enable');
    await call('Emulation.setDeviceMetricsOverride', { width: W, height: H, screenWidth: W, screenHeight: H, deviceScaleFactor: 1, mobile: false });
    await sleep(500); const load = loadavg()[0];
    await call('Page.navigate', { url: `https://127.0.0.1:${front}/?hz=60` });
    for (let i = 0; i < (sec + 15) * 10 && !out.includes('READY'); i++) await sleep(100);
    if (!out.includes('READY')) throw Error('never finished: ' + out + log.join(' | '));
    await sleep(200);
    const px = gunzipSync(Buffer.from(await js(`(async () => { const d = ctx.getImageData(0, 0, W, H).data; let s = ''; const b = new Uint8Array(await new Response(new Blob([d]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer());
      for (let i = 0; i < b.length; i += 32768) s += String.fromCharCode(...b.subarray(i, i + 32768)); return btoa(s); })()`), 'base64')), want = readFileSync(join(dir, 'want.bgra'));
    let wrong = px.length === want.length ? 0 : 1e9;
    for (let i = 0; i < want.length; i += 4) if (px[i] !== want[i + 2] || px[i + 1] !== want[i + 1] || px[i + 2] !== want[i]) wrong++;
    const t = JSON.parse(readFileSync(join(dir, 'trace.json'))), shift = await js('performance.timeOrigin') - t.wall;   // their clock to ours
    const trips = t.trips.filter(x => !x[5]).sort((a, b) => a[0] - b[0] || a[3] - b[3]), start = t.drawn[0], late = [], early = [];
    let i = 0;
    for (const d of t.drawn) { while (i < trips.length && trips[i][0] < d) i++; if (i < trips.length) (d - start < 1000 ? early : late).push(+(trips[i][3] + shift - d).toFixed(2)); }
    const exact = [];
    for (const [k, d] of t.drawn.entries()) {
      const next = t.drawn[k + 1] ?? Infinity, some = t.trips.filter(x => x[5] && x[0] === d);
      if (next - d > 300 && some.length) exact.push(+Math.min(next - d, Math.max(...some.map(x => x[3])) + shift - d).toFixed(1));
    }
    const drawing = Math.round((t.drawn.at(-1) - start) / 10) + 100;   // not the wait at the end
    proxy.kill(); for (let i = 0; i < 40 && !ready.endsWith(']\n'); i++) await sleep(25);
    const queue = JSON.parse(ready.match(/QUEUE (.*)/)?.[1] ?? '[]').slice(0, drawing);
    const bytes = t.trips.reduce((s, x) => s + x[4], 0), span = (t.drawn.at(-1) - start) / 1000;
    ws.close();
    return { scene, net, seed, queue, load, late, early, exact, first: early[0], mbit: bytes * 8e-6 / span, rate: trips.length / span, wrong, codec: out.match(/RESULT.*/)[0], ...(process.env.SAID ? { said: out } : {}), log: [...new Set(log)].slice(0, 5),
      refine: t.trips.filter(x => x[5]).length, still: +out.match(/after=(\d+)ms/)[1], open: start - shift,
      ...(flags.includes('--trips') ? { trips: t.trips.map(x => [x[0] - start, x[1] - start, x[2] + shift - start, x[3] + shift - start, ...x.slice(4)].map(v => +v.toFixed(1))) } : {}) };
  } finally { browser.kill(); engine.kill(); proxy.kill(); await Promise.race([gone, sleep(3000)]); await sleep(200); rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); }
}

if (flags[0] === '--read') table(flags.slice(1).flatMap(f => readFileSync(f, 'utf8').trim().split('\n').map(JSON.parse)));
else {
  const rows = [], [A, B] = flags, size = opt('--size', '1920x1200').split('x').map(Number), first = +opt('--seed', 1);
  for (const net of opt('--net', 'wifi').split(',')) for (const scene of opt('--scenes', 'typing,flip,scroll,video').split(','))
    for (let k = 0; k < +opt('--runs', 4); k++) for (const name of ((k + first) % 2 ? 'BA' : 'AB')) {   // by the seed, so short series take turns too
      try {
        const r = { name: name === 'A' ? opt('--a', 'before') : opt('--b', 'after'), ...await run(name === 'A' ? A : B, scene, net, first + k, +opt('--seconds', 6), size) };
        rows.push(r); if (opt('--log')) appendFileSync(opt('--log'), JSON.stringify(r) + '\n');
        if (r.wrong || r.log.length) console.log('NOTE', name, scene, r.wrong, 'wrong pixels', r.log.join(' | '), r.codec);
      } catch (e) { console.log('failed', name, scene, e.message); process.exitCode = 1; }
    }
  table(rows);
  if (rows.some(r => r.wrong)) process.exitCode = 1;
}
