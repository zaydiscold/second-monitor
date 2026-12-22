// Checks who gets in and what a badly behaved page can do, on the real server.
//   node tools/connection.mjs
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
process.env.NODE_TLS_REJECT_UNAUTHORIZED = '0'; process.removeAllListeners('warning'); process.on('warning', () => {});
const sleep = ms => new Promise(r => setTimeout(r, ms));
const dir = mkdtempSync(join(tmpdir(), 'smconn-')), port = 21000 + Math.floor(Math.random() * 2000);
const engine = spawn(new URL('../.build/release/smbench', import.meta.url).pathname, [port, dir, 1280, 800, 60, 'video', 600, 'pair'].map(String));
let out = ''; engine.stdout.on('data', d => out += d);
while (!out.includes('listening')) await sleep(30);
await sleep(400);
let bad = 0;
const check = (name, ok, more = '') => { console.log(ok ? 'ok  ' : 'FAIL', name, ok ? '' : more); if (!ok) bad++; };
const base = `https://127.0.0.1:${port}`;
const hello = { t: 'hello', name: 'Test', w: 1280, h: 800, dpr: 1, hz: 60, video: true };
const open = (origin = base) => new Promise(done => {
  const s = new WebSocket(`wss://127.0.0.1:${port}/ws`, { headers: { Origin: origin } });
  const c = { s, msgs: [], bytes: 0, n: 0, closed: false, ack: true, say: m => s.send(JSON.stringify(m)),
    kinds: () => c.msgs.map(m => m.t), until: async (t, ms = 3000) => { for (let i = 0; i < ms / 20; i++) { const m = c.msgs.find(m => m.t === t); if (m) return m; await sleep(20); } } };
  s.binaryType = 'arraybuffer';
  s.onmessage = e => {
    if (typeof e.data === 'string') { const m = JSON.parse(e.data); c.msgs.push(m); if (m.t === 'hb' && c.ack) c.say({ t: 'hb', s: m.s, c: performance.now() }); return; }
    c.bytes += e.data.byteLength; c.n++;
    if (c.ack) c.say({ t: 'ack', id: new DataView(e.data).getUint32(4, true), at: performance.now() });
  };
  s.onclose = () => { c.closed = true; done(c); }; s.onerror = () => {}; s.onopen = () => done(c);
});
try {
  check('another web page cannot connect', (await open('https://evil.example')).closed);
  const r = await fetch(base + '/');
  check('page is served, not framed or cached', r.ok && r.headers.get('x-frame-options') === 'DENY' && r.headers.get('cache-control') === 'no-store');
  check('unknown paths are refused', (await fetch(base + '/../settings.json')).status === 404 && (await fetch(base + '/', { method: 'POST' })).status === 405);
  const bare = await fetch(`http://127.0.0.1:${port}/`, { redirect: 'manual' });
  check('leaving out https:// leads to the right address', bare.status === 307 && bare.headers.get('location') === base + '/');
  const noKey = await new Promise(r => { const s = new WebSocket(`ws://127.0.0.1:${port}/ws`, { headers: { Origin: `http://127.0.0.1:${port}` } }); s.onopen = () => r(false); s.onerror = () => r(true); });
  check('and never to an unencrypted picture', noKey);
  check('unencrypted port is off by default', await fetch(`http://127.0.0.1:${port + 1}/`).then(() => false, () => true));

  const page = await r.text(), build = page.match(/build: '([0-9a-f]{12})'/)?.[1];
  const old = await open(); old.say({ ...hello, build: 'older' });
  check('a page from before an update is told to reload', !!build && !!await old.until('reload') && !old.kinds().includes('pair')); old.s.close();
  const a = await open(); a.say({ ...hello, build });
  const pair = await a.until('pair');
  await sleep(500); a.say({ t: 'key' }); a.say({ t: 'view', ...hello, t: 'view' }); await sleep(300);
  check('a stranger gets a number and no picture', /^\d{4}$/.test(pair?.code) && a.n === 0 && !a.kinds().includes('screen'));
  const b = await open(); b.say(hello);
  check('a second stranger has to wait', !!await b.until('wait')); b.s.close();
  engine.stdin.write('deny\n');
  check('Don’t Allow closes it', !!await a.until('refused') && (await sleep(200), a.closed) && a.n === 0);

  await sleep(2600);
  const c = await open(); c.say(hello); await c.until('pair'); engine.stdin.write('allow\n');
  const token = (await c.until('token'))?.token; await c.until('screen'); await sleep(700);
  check('Allow gives a secret and a moving picture', token?.length === 64 && c.n > 20, `${token} ${c.n}`);
  check('secrets on disk are private', (statSync(join(dir, 'settings.json')).mode & 0o77) === 0 && (statSync(join(dir, 'identity.p12')).mode & 0o77) === 0);

  const d = await open(); d.say({ ...hello, token });
  check('a known computer is back at once', !!await d.until('screen') && !d.kinds().includes('pair'));
  await sleep(200); check('and replaces the old window', c.kinds().includes('replaced') && c.closed);
  d.say({ t: 'view', name: 'Test', w: 1600, h: 1000, dpr: 1.25, hz: 60, video: true }); await sleep(500);
  const last = d.msgs.filter(m => m.t === 'screen').at(-1);
  check('a new window size is followed', last.w === 1600 && last.pw === 1280, JSON.stringify(last));

  d.ack = false; await sleep(300); const n0 = d.n; await sleep(1500);
  check('nothing piles up for a page that stopped drawing', d.n - n0 <= 2, d.n - n0); 
  for (let i = 0; i < 100 && !d.closed; i++) await sleep(80);
  check('a page that went silent is let go', d.closed);

  const e = await open(); e.say({ ...hello, token: token.replace(/^./, x => x === 'a' ? 'b' : 'a') });
  check('a wrong secret does not get in', !!await e.until('pair') && e.n === 0);
  const f = await open(); f.s.send('not json'); f.s.send('{"t":"hello","w":-5}'); f.s.send(JSON.stringify({ t: 'hello', w: 1e300, h: 'x' })); await sleep(300);
  check('nonsense is turned away', f.closed);
  const g = await open(); g.s.send('x'.repeat(200000)); await sleep(300);
  check('oversized messages are turned away', g.closed);
  engine.stdin.write('deny\n'); await sleep(300); engine.stdin.write('forget\n'); await sleep(3000);
  const h = await open(); h.say({ ...hello, token });
  check('Forget All really forgets', !!await h.until('pair') && h.n === 0);
  h.s.close(); await sleep(3100);
  const k = await open(); k.say(hello); await k.until('pair'); engine.stdin.write('allow\n'); await k.until('screen');
  engine.stdin.write('quit\n'); await sleep(500);
  check('quitting the app leaves the page looking for it', k.closed && !k.kinds().includes('off'));
  check('nothing crashed', engine.exitCode === 0 && engine.signalCode === null);
} catch (e) { check('script', false, e.stack); }
engine.kill(); await sleep(200); rmSync(dir, { recursive: true, force: true });
process.exit(bad ? 1 : 0);
