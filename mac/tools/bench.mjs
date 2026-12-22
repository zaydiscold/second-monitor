// End to end check: the engine with a test picture, a real headless Chrome,
// and a comparison of every pixel once things are still.
//   node tools/bench.mjs [WIDTH HEIGHT HZ SECONDS] [--plain] [--scenes a,b] [--host IP]
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const flags = process.argv.slice(2), nums = flags.filter(x => /^\d+$/.test(x)).map(Number);
const [W = 1920, H = 1200, HZ = 60, SEC = 6] = nums;
const opt = n => { const i = flags.indexOf(n); return i < 0 ? null : flags[i + 1]; };
const plain = flags.includes('--plain'), host = opt('--host') ?? '127.0.0.1';
const scenes = (opt('--scenes') ?? 'typing,scroll,video').split(',');
const chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const sleep = ms => new Promise(r => setTimeout(r, ms));
let failed = false;

for (const scene of scenes) {
  const dir = mkdtempSync(join(tmpdir(), 'smbench-')), port = 18000 + Math.floor(Math.random() * 2000), cdp = port + 3000;
  const args = [port, dir, W, H, HZ, scene, SEC, ...(plain ? ['plain'] : [])].map(String);
  const engine = spawn(new URL('../.build/release/smbench', import.meta.url).pathname, args);
  let out = ''; engine.stdout.on('data', d => out += d); engine.stderr.on('data', d => out += d);
  const gone = new Promise(r => engine.on('exit', r));
  while (!out.includes('listening')) await sleep(50);
  await sleep(400);
  const browser = spawn(chrome, ['--headless=new', `--remote-debugging-port=${cdp}`, `--user-data-dir=${dir}/chrome`,
    '--no-first-run', '--ignore-certificate-errors', '--hide-scrollbars', 'about:blank'], { stdio: 'ignore' });
  try {
    let list;
    for (let i = 0; i < 100 && !list; i++) { try { list = await (await fetch(`http://127.0.0.1:${cdp}/json`)).json(); } catch { await sleep(100); } }
    const ws = new WebSocket(list.find(t => t.type === 'page').webSocketDebuggerUrl);
    await new Promise(r => ws.onopen = r);
    let n = 0; const calls = new Map(), log = [];
    ws.onmessage = e => { const m = JSON.parse(e.data);
      if (m.id) { calls.get(m.id)(m.result ?? m.error); calls.delete(m.id); }
      if (m.method === 'Runtime.consoleAPICalled') log.push(m.params.args.map(a => a.value).join(' '));
      if (m.method === 'Runtime.exceptionThrown') log.push('EXCEPTION ' + m.params.exceptionDetails.exception?.description); };
    const call = (method, params = {}) => new Promise(r => { calls.set(++n, r); ws.send(JSON.stringify({ id: n, method, params })); });
    const js = async expression => (await call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })).result?.value;
    await call('Runtime.enable'); await call('Page.enable');
    await call('Emulation.setDeviceMetricsOverride', { width: W, height: H, screenWidth: W, screenHeight: H, deviceScaleFactor: 1, mobile: false });
    await call('Page.navigate', { url: plain ? `http://${host}:${port + 1}/?hz=${HZ}` : `https://${host}:${port}/?hz=${HZ}` });
    for (let i = 0; i < 100 && !await js('!!scr'); i++) await sleep(50);
    if (!await js('!!scr')) throw Error('page never connected: ' + JSON.stringify([await js('location.href'), await js('document.body?.innerText.slice(0, 200)'), log]));
    for (let i = 0; i < (SEC + 7) * 20 && !out.includes('READY'); i++) await sleep(50);
    if (!out.includes('READY')) throw Error('engine never finished');
    console.log(out.match(/RESULT.*/)?.[0] ?? 'no result: ' + out);
    await sleep(100);
    const got = await js(`(async () => { const d = ctx.getImageData(0, 0, W, H).data; let s = ''; const z = new Response(new Blob([d]).stream().pipeThrough(new CompressionStream('gzip')));
      const b = new Uint8Array(await z.arrayBuffer()); for (let i = 0; i < b.length; i += 32768) s += String.fromCharCode(...b.subarray(i, i + 32768)); return btoa(s); })()`);
    const { gunzipSync } = await import('node:zlib');
    const px = gunzipSync(Buffer.from(got, 'base64')), want = readFileSync(join(dir, 'want.bgra'));
    let bad = 0, worst = 0;
    for (let i = 0; i < want.length; i += 4) {
      const d = Math.max(Math.abs(px[i] - want[i + 2]), Math.abs(px[i + 1] - want[i + 1]), Math.abs(px[i + 2] - want[i]));
      if (d) { bad++; worst = Math.max(worst, d); }
    }
    console.log(`  pixels ${px.length / 4}, different ${bad}${bad ? ` (worst by ${worst})` : ', exact copy'}; codec ${await js('codec')}; video ${await js('canVideo')}`);
    if (bad || px.length !== want.length) failed = true;
    if (log.length) { console.log('  page said:', [...new Set(log)].slice(0, 5).join(' | ')); failed = true; }
    if (process.env.SHOT) { const s = await call('Page.captureScreenshot'); (await import('node:fs')).writeFileSync(process.env.SHOT, Buffer.from(s.data, 'base64')); }
    ws.close();
  } catch (e) { console.log('failed', e.message, out); failed = true; }
  browser.kill(); await Promise.race([gone, sleep(6000)]); engine.kill(); await sleep(300);
  rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit(failed ? 1 : 0);
