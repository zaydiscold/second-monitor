// Does the picture fill the browser window, whatever its size? A real Chrome
// is resized the way people do it, and what stays black is measured.
//   node tools/fit.mjs
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const sleep = ms => new Promise(r => setTimeout(r, ms));
const dir = mkdtempSync(join(tmpdir(), 'smfit-')), port = 24000 + Math.floor(Math.random() * 1000), cdp = port + 2000;
const engine = spawn(new URL('../.build/release/smbench', import.meta.url).pathname, [port, dir, 0, 0, 60, 'typing', 600].map(String));
let out = ''; engine.stdout.on('data', d => out += d);
while (!out.includes('listening')) await sleep(30);
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--remote-debugging-port=${cdp}`,
  `--user-data-dir=${dir}/chrome`, '--no-first-run', '--ignore-certificate-errors', 'about:blank'], { stdio: 'ignore' });
let bad = 0;
const check = (name, ok, more = '') => { console.log(ok ? 'ok  ' : 'FAIL', name, more); if (!ok) bad++; };
try {
  let list;
  for (let i = 0; i < 150 && !list; i++) { try { list = await (await fetch(`http://127.0.0.1:${cdp}/json`)).json(); } catch { await sleep(100); } }
  const ws = new WebSocket(list.find(t => t.type === 'page').webSocketDebuggerUrl);
  await new Promise(r => ws.onopen = r);
  let n = 0; const calls = new Map();
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id) { calls.get(m.id)(m.result ?? m.error); calls.delete(m.id); } };
  const call = (method, params = {}) => new Promise(r => { calls.set(++n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  const js = async expression => (await call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })).result?.value;
  // window in the page's own units, on a 1920x1200 display at 150%
  const size = (width, height, deviceScaleFactor = 1.5) => call('Emulation.setDeviceMetricsOverride',
    { width, height, screenWidth: 1280, screenHeight: 800, deviceScaleFactor, mobile: false });
  const now = () => js(`(() => { const r = $('stage').getBoundingClientRect(), d = devicePixelRatio;
    return { side: (innerWidth - r.width) * d, end: (innerHeight - r.height) * d, sharp: Math.abs(r.width * d - W) < .5 && Math.abs(r.height * d - H) < .5, W, H, pw: scr?.pw, ph: scr?.ph, round }; })()`);
  await size(1280, 672);
  await call('Page.navigate', { url: `https://127.0.0.1:${port}/?hz=60` });
  for (let i = 0; i < 100 && !await js('!!scr'); i++) await sleep(50);
  for (const [name, w, h, d] of [['window with toolbar and taskbar', 1280, 672], ['full screen', 1280, 800], ['odd size', 1101, 635],
    ['half the display', 640, 672], ['tall and narrow', 500, 700], ['zoomed to 110%', 1164, 611, 1.65], ['back to the window', 1280, 672]]) {
    await size(w, h, d);
    for (let i = 0; i < 60; i++) { await sleep(50); const s = await now(); if (i > 12 && s.side < 9 && s.end < 9 && s.sharp) break; }
    const s = await now();
    check(name, s.side >= -1 && s.side < 9 && s.end >= -1 && s.end < 9 && s.sharp, `picture ${s.W}x${s.H}, desktop ${s.pw}x${s.ph}, left over ${s.side.toFixed(1)} and ${s.end.toFixed(1)} px, sharp ${s.sharp}`);
  }
  const before = await now();
  await size(160, 28); await sleep(900); await size(1280, 672); await sleep(900);
  check('minimising changes nothing', (await now()).round === before.round, `${before.round} -> ${(await now()).round}`);
} catch (e) { check('script', false, e.stack); }
chrome.kill(); engine.kill(); await sleep(400); rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
process.exit(bad ? 1 : 0);
