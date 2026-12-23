// Makes the pictures the packer is measured on: five kinds of screen, drawn by
// Chrome from the text below, so anyone can make the same set again.
//   node corpus.mjs      writes corpus/NAME.WIDTHxHEIGHT.bgra
import { execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync, readdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
let seed = 7; const rnd = n => (seed = seed * 48271 % 2147483647) % n;
const words = 'the screen on left shows a window that moves when you drag it and every pixel must arrive before next frame because delay is what people feel most of all while typing words into code or reading long pages of quiet text'.split(' ');
const line = n => Array.from({ length: n }, () => words[rnd(words.length)]).join(' ');
const code = Array.from({ length: 60 }, (_, i) => `<span style="color:#6e7681">${String(i + 1).padStart(3)}</span>  ${'  '.repeat(rnd(4))}<span style="color:#ff7b72">${['let', 'func', 'if', 'return', 'guard'][rnd(5)]}</span> <span style="color:#d2a8ff">${words[rnd(40)]}</span>(<span style="color:#79c0ff">${rnd(999)}</span>) <span style="color:#a5d6ff">"${line(1 + rnd(5))}"</span>`).join('\n');
const pages = {
  code: `<body style="margin:0;background:#0d1117;color:#e6edf3;font:14px/20px Menlo"><div style="display:flex"><div style="width:240px;background:#010409;height:1008px;padding:12px;font:13px/24px -apple-system">${Array.from({ length: 30 }, () => words[rnd(40)] + '.swift').join('<br>')}</div><pre style="margin:12px;font:inherit">${code}</pre></div>`,
  article: `<body style="margin:0;background:#fff;color:#222;font:18px/28px Georgia"><div style="max-width:760px;margin:24px auto"><h1>${line(6)}</h1>${Array.from({ length: 9 }, () => `<p>${line(60)}</p>`).join('')}</div>`,
  sheet: `<body style="margin:0;font:12px/19px -apple-system"><table style="border-collapse:collapse;width:100%">${Array.from({ length: 52 }, (_, r) => `<tr style="background:${r % 2 ? '#fff' : '#f3f6fb'}">${Array.from({ length: 16 }, () => `<td style="border:1px solid #d0d7de;text-align:right;padding:0 6px">${(rnd(1e6) / 100).toFixed(2)}</td>`).join('')}</tr>`).join('')}</table>`,
  apps: `<body style="margin:0;background:linear-gradient(135deg,#1e3a8a,#9333ea 60%,#f97316);font:14px/20px -apple-system">${[[80, 60, 760, 560], [560, 300, 900, 600], [1300, 90, 520, 420]].map(([x, y, w, h]) => `<div style="position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${h}px;background:#fffffff2;border-radius:12px;box-shadow:0 18px 50px #0008;overflow:hidden"><div style="height:36px;background:#e8e8ed"></div><div style="padding:16px">${line(90)}</div></div>`).join('')}`,
};
const dir = mkdtempSync(join(tmpdir(), 'corpus-'));
const toRaw = (png, name, w, h) => execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', png, '-vf', `scale=${w}:${h}`, '-f', 'rawvideo', '-pix_fmt', 'bgra', `corpus/${name}.${w}x${h}.bgra`]);
for (const [name, body] of Object.entries(pages)) for (const s of [1, 2]) {
  const page = join(dir, name + '.html'), png = join(dir, name + '.png');
  writeFileSync(page, '<!doctype html><meta charset=utf8><style>*{box-sizing:border-box}html{overflow:hidden}</style>' + body);
  try { execFileSync(chrome, ['--headless=new', `--user-data-dir=${dir}/c`, '--no-first-run', '--hide-scrollbars', `--force-device-scale-factor=${s}`, '--window-size=1920,1008', `--screenshot=${png}`, 'file://' + page], { stdio: 'ignore', timeout: 40000 }); } catch (e) { console.log(name, s, e.code); }
  toRaw(png, `${name}@${s}`, 1920 * s, 1008 * s);
}
const wall = '/System/Library/Desktop Pictures', pic = readdirSync(wall).filter(f => /\.(heic|jpg|png)$/.test(f)).sort()[0];
if (pic) { execFileSync('sips', ['-s', 'format', 'png', '-Z', '1920', join(wall, pic), '--out', join(dir, 'p.png')], { stdio: 'ignore' }); toRaw(join(dir, 'p.png'), 'photo@1', 1920, 1008); console.log('photo:', pic); }
rmSync(dir, { recursive: true, force: true });
