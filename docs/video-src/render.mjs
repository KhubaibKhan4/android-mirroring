// Renders promo.html to frames with headless Chrome (DevTools protocol), then encodes an MP4 with ffmpeg.
// Usage: node render.mjs <output.mp4> [fps]   (or --still 12.5 out.png to render one frame)
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const PORT = 9400 + Math.floor(Math.random() * 400);
const W = 1920, H = 1080;

const still = process.argv[2] === '--still';
const output = resolve(still ? process.argv[4] : process.argv[2] ?? 'promo.mp4');
const fps = still ? 30 : Number(process.argv[3] ?? 30);

const profile = mkdtempSync(join(tmpdir(), 'promo-chrome-'));
const chrome = spawn(CHROME, ['--headless=new', `--remote-debugging-port=${PORT}`, `--user-data-dir=${profile}`,
  '--hide-scrollbars', '--disable-gpu', '--force-color-profile=srgb', `--window-size=${W},${H}`, 'about:blank'],
  { stdio: 'ignore' });

const sleep = ms => new Promise(r => setTimeout(r, ms));
let targets;
for (let i = 0; i < 100; i++) {
  try { targets = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json(); if (targets.length) break; } catch {}
  await sleep(100);
}
const page = targets.find(t => t.type === 'page');
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise(r => ws.addEventListener('open', r, { once: true }));
let nextId = 0;
const pending = new Map();
ws.addEventListener('message', e => {
  const msg = JSON.parse(e.data);
  if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
});
const send = (method, params = {}) => new Promise((res, rej) => {
  const id = ++nextId;
  pending.set(id, m => m.error ? rej(new Error(JSON.stringify(m.error))) : res(m.result));
  ws.send(JSON.stringify({ id, method, params }));
});

await send('Page.enable');
await send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: 1, mobile: false });
await send('Page.navigate', { url: pathToFileURL(join(here, 'promo.html')).href });
for (let i = 0; i < 100; i++) {
  const r = await send('Runtime.evaluate', { expression: 'document.readyState === "complete" && !!window.render && [...document.images].every(i => i.complete)', returnByValue: true });
  if (r.result.value) break;
  await sleep(100);
}
const duration = (await send('Runtime.evaluate', { expression: 'window.DURATION', returnByValue: true })).result.value;

async function frame(t) {
  await send('Runtime.evaluate', { expression: `render(${t})` });
  const shot = await send('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width: W, height: H, scale: 1 } });
  return Buffer.from(shot.data, 'base64');
}

try {
  if (still) {
    writeFileSync(output, await frame(Number(process.argv[3])));
  } else {
    const ffmpeg = spawn('ffmpeg', ['-y', '-loglevel', 'error', '-f', 'image2pipe', '-framerate', String(fps), '-i', '-',
      '-c:v', 'libx264', '-preset', 'slow', '-crf', '18', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', output],
      { stdio: ['pipe', 'inherit', 'inherit'] });
    const total = Math.round(duration * fps);
    for (let i = 0; i < total; i++) {
      const png = await frame(i / fps);
      if (!ffmpeg.stdin.write(png)) await new Promise(r => ffmpeg.stdin.once('drain', r));
      if (i % fps === 0) process.stdout.write(`\r${Math.round((i / total) * 100)}%`);
    }
    ffmpeg.stdin.end();
    await new Promise((res, rej) => ffmpeg.on('close', c => c === 0 ? res() : rej(new Error('ffmpeg ' + c))));
    process.stdout.write('\rdone\n');
  }
} finally {
  ws.close();
  chrome.kill();
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}
