// Opens the installed app's page in headless Chrome with a given secret and
// checks that nothing on the real screen is ever missed.
//   node tools/live.mjs URL TOKEN WIDTH HEIGHT DPR [COMMAND to run while watching]
import { spawn, execFile } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const [url, token, W, H, DPR, cmd] = process.argv.slice(2), sleep = ms => new Promise(r => setTimeout(r, ms));
const dir = mkdtempSync(join(tmpdir(), 'smlive-')), cdp = 24000 + Math.floor(Math.random() * 2000);
const b = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--remote-debugging-port=${cdp}`, `--user-data-dir=${dir}`, '--no-first-run', '--ignore-certificate-errors', 'about:blank'], { stdio: 'ignore' });
let code = 1;
try {
  let l; for (let i = 0; i < 80 && !l; i++) { try { l = await (await fetch(`http://127.0.0.1:${cdp}/json`)).json(); } catch { await sleep(100); } }
  const ws = new WebSocket(l.find(t => t.type === 'page').webSocketDebuggerUrl); await new Promise(r => ws.onopen = r);
  let n = 0; const calls = new Map(), log = [];
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id) { calls.get(m.id)(m.result ?? m.error); calls.delete(m.id); } if (m.method === 'Runtime.consoleAPICalled') log.push(m.params.args.map(a => a.value).join(' ')); if (m.method === 'Runtime.exceptionThrown') log.push('EXCEPTION ' + m.params.exceptionDetails.exception?.description); };
  const call = (method, params = {}) => new Promise(r => { calls.set(++n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  const js = async x => (await call('Runtime.evaluate', { expression: x, awaitPromise: true, returnByValue: true })).result?.value;
  await call('Runtime.enable'); await call('Page.enable');
  await call('Emulation.setDeviceMetricsOverride', { width: W / DPR | 0, height: H / DPR | 0, screenWidth: W / DPR | 0, screenHeight: H / DPR | 0, deviceScaleFactor: +DPR, mobile: false });
  await call('Page.addScriptToEvaluateOnNewDocument', { source: `localStorage.setItem('token','${token}')` });
  const t0 = performance.now();
  await call('Page.navigate', { url: url + '/?hz=60' + (process.env.SCREEN ? '&screen=' + process.env.SCREEN : '') });
  for (let i = 0; i < 160 && !await js('!!scr && newest.some(v => v)'); i++) await sleep(50);
  const state = await js('scr ? JSON.stringify(scr) : document.body.innerText.slice(0, 300) + " / " + document.getElementById("toast").textContent');
  console.log('page:', state, 'after', Math.round(performance.now() - t0), 'ms');
  if (!await js('!!scr')) throw Error('no picture');
  await sleep(700);
  let ran = ''; if (cmd) execFile(cmd, (e, o) => ran = o + (e && !o ? e.message : ''));
  for (let i = 0; i < 4; i++) { await sleep(1000); console.log('  ' + await js('JSON.stringify(window.__stats)')); if (i === 1 && process.env.MID) writeFileSync(process.env.MID, Buffer.from((await call('Page.captureScreenshot')).data, 'base64')); }
  // quiet once nothing has been painted for a while
  const quiet = async () => { let was = '', same = 0; for (let i = 0; i < 80 && same < 6; i++) { await sleep(100); const now = await js('String(Math.max(...newest))'); same = now === was ? same + 1 : 0; was = now; } return same >= 6; };
  await sleep(1500); const still = await quiet();
  const grab = `ctx.getImageData(0, 0, W, H).data`;
  await js(`window.__a = ${grab}; send({t: 'key'}); 1`); const again = await quiet();
  if (!still || !again) console.log('note: the screen never went still, so the comparison is not fair');
  const r = await js(`(() => { const a = window.__a, b = ${grab}; let n = 0, worst = 0, box = [W, H, 0, 0]; for (let i = 0; i < a.length; i += 4) if (a[i] !== b[i] || a[i+1] !== b[i+1] || a[i+2] !== b[i+2]) { n++; worst = Math.max(worst, Math.abs(a[i]-b[i]), Math.abs(a[i+1]-b[i+1]), Math.abs(a[i+2]-b[i+2])); const x = i / 4 % W, y = i / 4 / W | 0; box = [Math.min(box[0], x), Math.min(box[1], y), Math.max(box[2], x), Math.max(box[3], y)]; } return JSON.stringify({pixels: a.length / 4, stale: n, worst, box, colours: new Set(new Uint32Array(b.buffer)).size}); })()`);
  console.log('missed changes:', r, ran.trim());
  const s = await call('Page.captureScreenshot'); writeFileSync(process.env.SHOT ?? join(tmpdir(), 'live.png'), Buffer.from(s.data, 'base64'));
  if (log.length) console.log('page said:', [...new Set(log)].slice(0, 5).join(' | '));
  code = JSON.parse(r).stale || log.length ? 1 : 0;
} catch (e) { console.log('failed:', e.message); }
b.kill(); await sleep(300); rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); process.exit(code);
