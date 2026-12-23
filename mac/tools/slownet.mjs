// A slow, uneven Wi-Fi between a browser and the app, without admin rights:
// a TCP proxy with a delay, jitter, a rate limit, short stalls and TCP's slow
// start. Chance comes from the seed and the time since the connection began,
// so two versions of the app meet the same network.
//   node tools/slownet.mjs LISTEN TARGET [wifi|weak|fade|replies|steady|clean] [SEED]
// It stands in for the app's kernel too: when asked to end (SIGTERM) it prints
// how much the app had waiting, looked at every 10 ms while the page was open.
// "unsent" is what no radio has taken yet, "unanswered" adds what is on its
// way, which together is the Send-Q of netstat.
import net from 'node:net';
import { pathToFileURL } from 'node:url';

export const nets = {
  //       Mbit/s, ms each way, jitter up to ms, a stall about every ms, of ms, slowdown to Mbit/s
  wifi:  { rate: 60, delay: 10, jitter: 50, every: 2000, stall: 100 },
  weak:  { rate: 20, delay: 12, jitter: 50, every: 1500, stall: 120 },
  fade:  { rate: 60, delay: 10, jitter: 50, every: 2000, stall: 100, fade: 12 },  // seconds 3 and 4 of every 5
  replies: { rate: 60, delay: 10, jitter: 50, every: 2000, stall: 100, back: 2000 },   // a download starts after a second, and only what the browser says waits behind it, up to this long
  steady: { rate: 60, delay: 10, jitter: 0 },
  clean: { rate: 0, delay: 0, jitter: 0 },
};

/** A number from 0 to 1 that depends on nothing but its arguments. */
function chance(seed, kind, i) {
  let h = Math.imul(seed ^ 0x9e3779b9, 0x85ebca6b) ^ Math.imul(kind + 1, 0xc2b2ae35) ^ Math.imul(i + 1, 0x27d4eb2f);
  h = Math.imul(h ^ h >>> 15, 0x2c1b3c6d); h = Math.imul(h ^ h >>> 12, 0x297a2d39);
  return ((h ^ h >>> 15) >>> 0) / 2 ** 32;
}

/** What the air is like at a time, in ms since the start. */
export function air(n, seed) {
  const stalls = [];
  if (n.every) for (let i = 0, t = 0; i < 400; i++) {
    t += n.every * (.5 + chance(seed, 1, i)); const long = n.stall * (.6 + .8 * chance(seed, 2, i));
    stalls.push([t, t + long]); t += long;
  }
  /** A line that grows and shrinks behind somebody's download, half a second between two lengths. */
  const line = t => { if (t < 1000) return 0; const i = Math.floor(t / 500), at = k => 50 + n.back * chance(seed, 5, k) ** 2; return at(i) + (at(i + 1) - at(i)) * (t / 500 - i); };
  return {
    /** The first moment from t on when something can be sent. */
    open(t) { for (const [a, b] of stalls) { if (t < a) break; if (t < b) return b; } return t; },
    /** Mostly a few ms, now and then up to the most. Two directions, 20 ms pieces. */
    delay(t, way) { return (n.back && !way ? line(t) : 0) + n.delay + n.jitter * chance(seed, 3 + way, Math.floor(t / 20)) ** 12; },
    rate(t) { return (n.fade && t % 5000 >= 2000 && t % 5000 < 4000 ? n.fade : n.rate) * 125; },  // bytes per ms
  };
}

const SEG = 1448;
/** One direction: bytes in, the same bytes out, later. */
function pipe(from, to, way, a, n, start, seen) {
  const now = () => performance.now() - start, wait = [], due = [[], []];   // what is on its way there, and the receipts
  let free = 0, last = 0, window = n.back ? Infinity : 10 * SEG, flying = 0;   // with `back`, TCP is up to speed already
  const jobs = [b => { if (!to.destroyed) to.write(b); },
    b => { flying -= b.length; if (!n.back) window = Math.min(window + b.length, Math.max(20 * SEG, n.rate * 125 * (2 * n.delay + 30))); push(); }];
  const timers = [null, null];
  function serve(k) {   // one timer per queue, or pieces would overtake each other
    timers[k] = null;
    while (due[k].length && due[k][0][0] - now() <= .3) jobs[k](due[k].shift()[1]);
    if (due[k].length && !timers[k]) timers[k] = setTimeout(serve, Math.max(0, due[k][0][0] - now() - .2), k);
  }
  function push() {
    while (wait.length && flying < window) {
      const t = now(); let b = wait[0];
      const most = Math.min(8 * SEG, Math.max(SEG, window - flying));
      if (b.length > most) { wait[0] = b.subarray(most); b = b.subarray(0, most); } else wait.shift();
      const go = a.open(Math.max(t, free)); free = go + b.length / a.rate(go);
      last = Math.max(last, a.open(free) + a.delay(free, way));   // in order, as TCP hands it over
      flying += b.length;
      // the receipt comes back later: slow start, then a window that suits the link
      due[0].push([last, b]); due[1].push([Math.max(last + a.delay(last, 1 - way), due[1].at(-1)?.[0] ?? 0), b, free]);
    }
    for (const k of [0, 1]) if (due[k].length && !timers[k]) timers[k] = setTimeout(serve, Math.max(0, due[k][0][0] - now() - .2), k);
  }
  if (seen) {
    const t = setInterval(() => {
      const now_ = now(); let onAir = 0;
      for (const [, b, left] of due[1]) if (left > now_) onAir += b.length;
      seen.push([wait.reduce((s, b) => s + b.length, onAir), wait.reduce((s, b) => s + b.length, flying)]);
    }, 10);
    from.on('close', () => clearInterval(t));
  }
  from.on('data', d => { if (!n.rate) return void to.write(d); wait.push(d); push(); });
}

export function slownet(listen, target, kind = 'wifi', seed = 1, queues = []) {
  const n = nets[kind];
  const server = net.createServer({ noDelay: true }, c => {
    const s = net.connect({ port: target, host: '127.0.0.1', noDelay: true }), start = performance.now(), a = air(n, seed), seen = []; queues.push(seen);
    pipe(c, s, 0, a, n, start); pipe(s, c, 1, a, n, start, seen);
    for (const [x, y] of [[c, s], [s, c]]) { x.on('error', () => y.destroy()); x.on('end', () => setTimeout(() => y.end(), 200)); x.on('close', () => setTimeout(() => y.destroy(), 300)); }
  });
  return new Promise(r => server.listen(listen, '127.0.0.1', () => r(server)));
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const [listen, target, kind, seed] = process.argv.slice(2);
  const queues = [];
  process.on('SIGTERM', () => {   // the longest connection is the picture
    const q = queues.reduce((a, b) => b.length > a.length ? b : a, []);
    process.stdout.write('QUEUE ' + JSON.stringify(q) + '\n', () => process.exit());
  });
  await slownet(+listen, +target, kind, +(seed ?? 1), queues); console.log('listening');
}
