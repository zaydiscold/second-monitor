// Draws the test sequences: real pages in a headless Chrome of our own, one step of
// real use at a time, always the same for the same Chrome, fonts and seed.
//   node sequences.mjs OUT_DIR [main|other] [name-filter] [scale,scale]
// "other" is a second set (other words, fonts, colours, steps) that nothing was tuned on.
// File: "SMSQ", u32 width, height, frames; then per frame u32 squares and for each
// u16 column, u16 row and the BGRA rows of that 64 pixel square (cut at the edges).
// Frame 0 has every square, later frames only those that changed.
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync, readFileSync, existsSync, mkdirSync, openSync, writeSync, closeSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { inflateSync } from 'node:zlib';

const chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const out = resolve(process.argv[2] || 'sequences'), set = process.argv[3] || 'main', only = process.argv[4] || '', scales = (process.argv[5] || '1,2').split(',').map(Number);
mkdirSync(out, { recursive: true });
const O = set === 'other';
let seed = O ? 4211 : 7;
const rnd = n => (seed = seed * 48271 % 2147483647) % n;
const words = (O
  ? 'quarterly river engine silver market follows bright copper wires across every harbour while seven quiet people measure light and write their numbers down before winter closes both roads again for nobody knows which answer holds'
  : 'the screen on left shows a window that moves when you drag it and every pixel must arrive before next frame because delay is what people feel most of all while typing words into code or reading long pages of quiet text').split(' ');
const word = () => words[rnd(words.length)];
const line = n => Array.from({ length: n }, word).join(' ');
const pick = a => a[rnd(a.length)];
const mono = O ? 'Monaco' : 'Menlo', serif = O ? 'Palatino' : 'Georgia', sans = O ? 'Helvetica Neue' : '-apple-system';
const c = O ? { bg: '#fffdf6', fg: '#3b3a36', side: '#f1ecdf', key: '#a626a4', name: '#4078f2', num: '#986801', str: '#50a14f', dim: '#b9b4a6' }
            : { bg: '#0d1117', fg: '#e6edf3', side: '#010409', key: '#ff7b72', name: '#d2a8ff', num: '#79c0ff', str: '#a5d6ff', dim: '#6e7681' };
const codeLine = i => `<div class=l><span style="color:${c.dim}">${String(i + 1).padStart(4)}</span>  ${'  '.repeat(rnd(4))}<span style="color:${c.key}">${pick(['let', 'func', 'if', 'return', 'guard'])}</span> <span style="color:${c.name}">${word()}</span>(<span style="color:${c.num}">${rnd(999)}</span>) <span style="color:${c.str}">"${line(1 + rnd(5))}"</span></div>`;
const editor = (n, id = 'ed') => `<div style="display:flex;height:1008px;background:${c.bg};color:${c.fg}"><div style="width:240px;flex:none;background:${c.side};padding:12px;box-sizing:border-box;font:13px/24px ${sans}">${Array.from({ length: 36 }, () => word() + '.swift').join('<br>')}</div><div id=${id} style="flex:1;overflow:hidden;font:14px/20px ${mono};white-space:pre;padding:12px">${Array.from({ length: n }, (_, i) => codeLine(i)).join('')}</div></div>`;
const article = n => `<div style="max-width:760px;margin:24px auto;font:18px/28px ${serif};color:#222"><h1>${line(6)}</h1>${Array.from({ length: n }, () => `<p>${line(40 + rnd(50))}</p>`).join('')}</div>`;
// uneven steps of a hand on a trackpad: speeds up, slows down, turns round once
const drift = (n, top) => { const a = []; let v = 3; for (let i = 0; i < n; i++) { v = Math.max(1, Math.min(top, v + rnd(15) - (i % 14 > 8 ? 13 : 4))); a.push(i > n * 0.7 ? -v : v); } return a; };
const scroll = (sel, n, top = 90) => `const el=${sel}, d=${JSON.stringify(drift(n, top))}; window.step=i=>{ el.scrollTop += d[i-1]; };`;

const wall = '/System/Library/Desktop Pictures';
const photos = (dir, n) => {
  const names = execFileSync('find', [wall, '-maxdepth', '2', '(', '-name', '*.heic', '-o', '-name', '*.jpg', ')', '-size', '+400k']).toString().trim().split('\n').sort();
  if (!names[0]) throw Error('no pictures in ' + wall);
  return Array.from({ length: n }, (_, i) => { const f = join(dir, `p${i}.jpg`); execFileSync('sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '88', '-Z', '1600', names[(i * 5 + (O ? 2 : 0)) % names.length], '--out', f], { stdio: 'ignore' }); return 'data:image/jpeg;base64,' + readFileSync(f).toString('base64'); });
};

const pages = {
  typing: () => [`<body style="margin:0">${editor(48)}<script>
    const text=${JSON.stringify(line(30))}, row=document.querySelectorAll('.l')[${O ? 31 : 17}]; row.innerHTML='<span style="color:${c.dim}">   x</span>      <span style="color:${c.str}" id=t></span><span id=k style="display:inline-block;width:2px;height:18px;vertical-align:-4px;background:${c.name}"></span>';
    window.step=i=>{ if(i%9==8){ k.style.visibility=k.style.visibility=='hidden'?'visible':'hidden'; return; } k.style.visibility='visible'; t.textContent = i%13==12 ? t.textContent.slice(0,-1) : t.textContent+text[t.textContent.length]; };</script>`, 60],
  prose: () => [`<body style="margin:0;background:#fff"><div style="max-width:760px;margin:24px auto;font:18px/28px ${serif};color:#222"><p>${line(60)}</p><p id=p>${line(12)}</p>${Array.from({ length: 6 }, () => `<p>${line(60)}</p>`).join('')}</div><script>
    const add=${JSON.stringify(line(24))}, was=p.textContent, tail=${JSON.stringify(' ' + line(50))}; p.textContent=was+tail; window.step=i=>{ p.textContent=was+' '+add.slice(0,i)+tail; };</script>`, 40],
  scrolltext: () => [`<body style="margin:0;background:#fff"><div id=s style="height:1008px;overflow:hidden">${article(40)}</div><script>${scroll('s', 40)}</script>`, 40],
  scrollcode: () => [`<body style="margin:0">${editor(420)}<script>${scroll('ed', 40, 120)}</script>`, 40],
  scrollphotos: d => { const ph = photos(d, 6); return [`<body style="margin:0;background:#fafafa"><div id=s style="height:1008px;overflow:hidden"><div style="max-width:1100px;margin:auto;font:17px/26px ${sans}">${ph.map((p, i) => `<h2>${line(5)}</h2><p>${line(50)}</p><img src="${p}" style="width:${i % 2 ? 1100 : 860}px;border-radius:10px">`).join('')}</div></div><script>s.scrollTop=300;${scroll('s', 40)}</script>`, 40]; },
  window: () => [`<body style="margin:0;overflow:hidden">${editor(48)}<div id=w style="position:absolute;left:300px;top:120px;width:760px;height:520px;background:#fff;border-radius:11px;box-shadow:0 18px 50px rgba(0,0,0,.45);overflow:hidden"><div style="height:38px;background:#e9e9ea;font:600 13px/38px ${sans};text-align:center">${line(3)}</div><div style="padding:0 24px;font:15px/23px ${serif}">${Array.from({ length: 5 }, () => `<p>${line(48)}</p>`).join('')}</div></div><script>
    const mv=${JSON.stringify(Array.from({ length: 40 }, (_, i) => [(i < 24 ? 1 : -1) * (2 + rnd(26)), rnd(23) - 8]))}; let x=300,y=120; window.step=i=>{ x+=mv[i-1][0]; y+=mv[i-1][1]; w.style.left=x+'px'; w.style.top=y+'px'; };</script>`, 40],
  menu: () => [`<body style="margin:0">${editor(48)}<div style="position:absolute;left:420px;top:40px;width:280px;background:${O ? '#fff' : '#22272e'};color:${O ? '#222' : '#eee'};border-radius:8px;box-shadow:0 8px 30px rgba(0,0,0,.5);padding:6px;font:14px/26px ${sans}">${Array.from({ length: 18 }, () => `<div class=m style="padding:0 12px;border-radius:5px;display:flex;justify-content:space-between"><span>${line(1 + rnd(3))}</span><span style="opacity:.6">&#8984;${'ABCDEFGHJKLMN'[rnd(13)]}</span></div>`).join('')}</div><script>
    const m=document.querySelectorAll('.m'), o=${JSON.stringify(Array.from({ length: 30 }, (_, i) => Math.abs(i % 34 - 0) % 18))}; window.step=i=>{ m.forEach((e,j)=>{ const on=j==o[i-1]; e.style.background=on?'${O ? '#0a84ff' : '#316dca'}':''; e.style.color=on?'#fff':''; }); };</script>`, 30],
  tabs: () => { const tabs = [editor(48, 'e1'), `<div style="background:#fff;height:1008px;overflow:hidden">${article(10)}</div>`, sheet(16, 50), editor(47, 'e2'), `<div style="background:#f6f8fa;height:1008px;overflow:hidden;font:14px/21px ${sans};padding:20px;box-sizing:border-box">${Array.from({ length: 24 }, () => `<div style="background:#fff;border:1px solid #d0d7de;border-radius:6px;padding:9px 16px;margin:6px 0"><b style="color:#0969da">${line(4)}</b> <span style="color:#57606a">${line(12)}</span></div>`).join('')}</div>`];
    return [`<body style="margin:0;overflow:hidden"><div style="height:36px;background:#dee1e6;font:13px/36px ${sans};display:flex">${tabs.map((_, i) => `<div class=t style="width:220px;padding:0 14px;border-radius:8px 8px 0 0">${line(3)}</div>`).join('')}</div>${tabs.map(t => `<div class=p style="display:none">${t}</div>`).join('')}<script>
    const T=document.querySelectorAll('.t'),P=document.querySelectorAll('.p'); const go=n=>{T.forEach((e,i)=>e.style.background=i==n?'#fff':'');P.forEach((e,i)=>e.style.display=i==n?'':'none')}; go(0); const o=[1,2,0,3,4,1,3,2,4,0]; window.step=i=>go(o[i-1]);</script>`, 10]; },
  sheet: () => [`<body style="margin:0">${sheet(16, 52)}<script>
    const C=document.querySelectorAll('td'), W=16; let at=W*8+4, v=''; const sel=n=>{ C[at].style.outline=''; at=n; C[at].style.outline='2px solid #1a73e8'; C[at].style.outlineOffset='-2px'; v=''; }; sel(at); const D='${Array.from({ length: 200 }, () => rnd(10)).join('')}';
    window.step=i=>{ const k=i%6; if(k==5){ const r=Math.floor(at/W), tot=C[r*W+W-1], foot=C[51*W+at%W]; tot.textContent=(+D.slice(i,i+5)).toLocaleString('en-US'); foot.textContent=(+D.slice(i+3,i+9)).toLocaleString('en-US'); sel(i%4==1?at+1:at+W); } else { v+=D[i]; C[at].textContent=v; } };</script>`, 48],
  sticky: () => [`<body style="margin:0;background:#fff"><div id=s style="height:1008px;overflow:hidden;position:relative"><div style="position:sticky;top:0;height:64px;background:#24292f;color:#fff;font:600 16px/64px ${sans};padding:0 32px;box-shadow:0 1px 6px rgba(0,0,0,.4)">${line(8)}</div><div style="display:flex"><div style="position:sticky;top:64px;align-self:flex-start;width:260px;padding:20px;font:14px/28px ${sans};color:#57606a">${Array.from({ length: 26 }, () => line(2)).join('<br>')}</div><div style="flex:1">${article(40)}</div></div></div><script>${scroll('s', 40)}</script>`, 40],
  terminal: () => [`<body style="margin:0;background:#1e1e1e"><pre id=t style="margin:0;padding:8px;height:992px;overflow:hidden;color:#d4d4d4;font:13px/16px ${mono}"></pre><script>
    const L=${JSON.stringify(Array.from({ length: 160 }, (_, i) => rnd(4) ? `[${String(i).padStart(4, '0')}] ${pick(['info', 'warn', 'debug'])}  ${line(3 + rnd(12))}` : `    at ${word()}.${word()} (${word()}.js:${rnd(900)}:${rnd(80)})`))}; let n=62; const draw=()=>t.textContent=L.slice(Math.max(0,n-62),n).join('\\n'); draw(); window.step=i=>{ n+=1+i%3; draw(); };</script>`, 30],
  dialog: () => [`<body style="margin:0">${editor(48)}<div id=d style="display:none;position:absolute;inset:0;background:rgba(0,0,0,.4)"><div style="margin:260px auto;width:460px;background:#fff;border-radius:12px;padding:24px;font:15px/22px ${sans}"><h3 style="margin-top:0">${line(4)}</h3>${line(20)}</div></div><script>window.step=i=>{ d.style.display=i%2?'':'none'; };</script>`, 6],
};
function sheet(W, H) { return `<table style="border-collapse:collapse;width:100%;background:#fff;font:12px/18px ${sans}">${Array.from({ length: H }, (_, r) => `<tr style="background:${r % 2 ? '#fff' : O ? '#eef7ee' : '#f3f6fb'};height:19px">${Array.from({ length: W }, () => `<td style="border:1px solid #d0d7de;text-align:right;padding:0 6px">${(rnd(1e6) / 100).toLocaleString('en-US')}</td>`).join('')}</tr>`).join('')}</table>`; }

function png(b) { // 8 bit RGB or RGBA, not interlaced: all Chrome writes
  const w = b.readUInt32BE(16), h = b.readUInt32BE(20), n = { 2: 3, 6: 4 }[b[25]]; if (b[24] !== 8 || !n || b[28]) throw Error('png');
  const parts = []; for (let p = 8; p < b.length;) { const l = b.readUInt32BE(p); if (b.toString('latin1', p + 4, p + 8) === 'IDAT') parts.push(b.subarray(p + 8, p + 8 + l)); p += 12 + l; }
  const z = inflateSync(Buffer.concat(parts)), row = w * n, o = new Uint8Array(w * h * 4); let prev = new Uint8Array(row), cur = new Uint8Array(row);
  for (let y = 0, i = 0; y < h; y++) { const f = z[i++];
    for (let x = 0; x < row; x++) { const a = x < n ? 0 : cur[x - n], u = prev[x], q = x < n ? 0 : prev[x - n]; let p = 0;
      if (f === 1) p = a; else if (f === 2) p = u; else if (f === 3) p = (a + u) >> 1; else if (f === 4) { const t = a + u - q, da = Math.abs(t - a), du = Math.abs(t - u), dq = Math.abs(t - q); p = da <= du && da <= dq ? a : du <= dq ? u : q; }
      cur[x] = z[i++] + p; }
    for (let x = 0, s = 0, d = y * w * 4; x < w; x++, s += n, d += 4) { o[d] = cur[s + 2]; o[d + 1] = cur[s + 1]; o[d + 2] = cur[s]; o[d + 3] = 255; }
    [prev, cur] = [cur, prev]; }
  return { w, h, o };
}

const dir = mkdtempSync(join(tmpdir(), 'seq-'));
const port = 20000 + process.pid % 20000;
const proc = spawn(chrome, ['--headless=new', `--remote-debugging-port=${port}`, `--user-data-dir=${join(dir, 'profile')}`, '--no-first-run', '--hide-scrollbars', '--force-color-profile=srgb', '--disable-extensions', '--mute-audio', 'about:blank'], { stdio: 'ignore' });
const wait = ms => new Promise(r => setTimeout(r, ms));
let target; for (let i = 0; i < 80 && !target; i++) { await wait(250); try { target = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === 'page'); } catch {} }
const ws = new WebSocket(target.webSocketDebuggerUrl); await new Promise(r => ws.onopen = r);
let id = 0; const open = new Map(), on = new Map();
ws.onmessage = m => { const d = JSON.parse(m.data); if (d.id) { const [y, n] = open.get(d.id); open.delete(d.id); d.error ? n(Error(JSON.stringify(d.error))) : y(d.result); } else on.get(d.method)?.(); };
const send = (method, params = {}) => new Promise((y, n) => { open.set(++id, [y, n]); ws.send(JSON.stringify({ id, method, params })); });
try {
  await send('Page.enable');
  for (const [name, make] of Object.entries(pages)) {
    if (only && !only.split(',').includes(name)) continue;
    seed = (O ? 4211 : 7) + name.length * 1009 + name.charCodeAt(0);
    const [html, steps] = make(dir); writeFileSync(join(dir, 'page.html'), '<!doctype html><meta charset=utf8><style>*{caret-color:transparent}</style>' + html);
    for (const scale of scales) {
      await send('Emulation.setDeviceMetricsOverride', { width: 1920, height: 1008, deviceScaleFactor: scale, mobile: false });
      const loaded = new Promise(r => on.set('Page.loadEventFired', r)); await send('Page.navigate', { url: 'file://' + join(dir, 'page.html') }); await loaded;
      await send('Runtime.evaluate', { expression: 'document.fonts.ready.then(()=>Promise.all([...document.images].map(i=>i.decode())))', awaitPromise: true });
      const n = scale === 1 ? steps : Math.min(steps, 16), file = join(out, `${name}@${scale}.seq`), fd = openSync(file, 'w'); let last, total = 0;
      const head = Buffer.alloc(16); head.write('SMSQ'); head.writeUInt32LE(n + 1, 12);
      for (let i = 0; i <= n; i++) {
        if (i) { const r = await send('Runtime.evaluate', { expression: `step(${i}), new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r(1))))`, awaitPromise: true }); if (r.exceptionDetails) throw Error(name + ' ' + JSON.stringify(r.exceptionDetails)); }
        const { data } = await send('Page.captureScreenshot', { format: 'png' }); const f = png(Buffer.from(data, 'base64')); if (f.w !== 1920 * scale || f.h !== 1008 * scale) throw Error('size ' + f.w + 'x' + f.h);
        if (!i) { head.writeUInt32LE(f.w, 4); head.writeUInt32LE(f.h, 8); writeSync(fd, head); }
        const now = Buffer.from(f.o.buffer), chunks = []; let squares = 0;
        for (let r = 0; r * 64 < f.h; r++) for (let q = 0; q * 64 < f.w; q++) {
          const w = Math.min(64, f.w - q * 64) * 4, h = Math.min(64, f.h - r * 64), at = (r * f.w + q) * 256; let diff = !last;
          for (let y = 0; y < h && !diff; y++) diff = now.compare(last, at + y * f.w * 4, at + y * f.w * 4 + w, at + y * f.w * 4, at + y * f.w * 4 + w) !== 0;
          if (!diff) continue; squares++; const k = Buffer.alloc(4); k.writeUInt16LE(q, 0); k.writeUInt16LE(r, 2); chunks.push(k);
          for (let y = 0; y < h; y++) chunks.push(now.subarray(at + y * f.w * 4, at + y * f.w * 4 + w)); }
        const k = Buffer.alloc(4); k.writeUInt32LE(squares); writeSync(fd, k); if (squares) writeSync(fd, Buffer.concat(chunks)); if (i) total += squares; last = now;
      }
      closeSync(fd); console.log(`${name}@${scale}`, n, 'steps', (total / n).toFixed(1), 'squares a step');
    }
  }
} finally { ws.close(); proc.kill(); await wait(500); rmSync(dir, { recursive: true, force: true }); }
