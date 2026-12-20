// drive.mjs <build> <reps>: post-merge keyboard smoke, web client (Input source 2) on a German layout vs the Linux peer.
import { chromium } from '/drv/node_modules/playwright-core/index.mjs';
import { execSync, spawn } from 'child_process';
import fs from 'fs';
const build = process.argv[2], reps = +(process.argv[3] || 2);
const [id, pw] = fs.readFileSync('/work/cred-linux.txt', 'utf8').trim().split(/\s+/);
const key = fs.readFileSync('/work/srvkey.txt', 'utf8').trim();
const env = { ...process.env, DISPLAY: ':88' };
const log = (s) => { const l = `${new Date().toISOString().slice(11, 23)} ${s}`; fs.appendFileSync('/work/steps.log', l + '\n'); console.log(l); };
const sh = (c) => execSync(c, { env }).toString().trim();
const kc = (...a) => sh(`python3 /work/kc.py ${a.join(' ')}`);
const sleep = (s) => new Promise(r => setTimeout(r, s * 1000));
const move = (x, y) => sh(`xdotool mousemove ${x} ${y}`);
const click = (x, y) => { move(x, y); sh('sleep 0.2; xdotool click 1'); };
const shot = (n) => { sh(`import -window root /work/shots/${n}.png`); execSync(`sh -c "cat /work/peershot.req >/dev/null 2>&1; true"`); log(`shot ${n}`); };
const srv = spawn('python3', ['-m', 'http.server', '38080', '--bind', '127.0.0.1', '--directory', `/web/${build}`], { stdio: 'ignore' });
await sleep(1);
const browser = await chromium.launch({ executablePath: '/usr/bin/google-chrome', headless: false, env,
  args: ['--no-sandbox', '--window-position=0,0', '--window-size=960,880', '--no-first-run', '--disable-features=Translate'] });
const ctx = await browser.newContext({ viewport: null, permissions: ['clipboard-read', 'clipboard-write'] });
const page = await ctx.newPage();
// localhost is the development origin: no self-hosted licence or login gate, public server.
const base = 'http://localhost:38080/';
await page.goto(base);
await page.waitForFunction(() => typeof window.setByName === 'function', null, { timeout: 90000 });
await page.evaluate(([k]) => {
  setByName('option', JSON.stringify({ name: 'custom-rendezvous-server', value: '127.0.0.1:31116' }));
  setByName('option', JSON.stringify({ name: 'key', value: k }));
  setByName('option:local', JSON.stringify({ name: 'input-source', value: 'Input source 2' }));
}, [key]);
const src = await page.evaluate(() => getByName('option:local', 'input-source'));
log(`== build ${build} main.dart.js ${sh(`sha256sum /web/${build}/main.dart.js | cut -c1-16`)} input-source=${src}`);
await page.goto(`${base}#/${id}?password=${pw}`);
await page.reload();
await sleep(25);
shot(`${build}-connected`);
log(`ctl ${sh('setxkbmap -query | grep layout')}`);
log(`keyboard_mode=${await page.evaluate(() => getByName('option:session', 'keyboard_mode'))}`);
if (process.env.DRY) { await browser.close(); srv.kill(); process.exit(0); }
const IN = process.env.IN || '330,260', OUT = '1100,300';
const [ix, iy] = IN.split(','), [ox, oy] = OUT.split(',');
const chrome = () => sh('xdotool search --name "RustDesk Web Client" | tail -1');
if (process.env.TYPING) {
  log(`== WT1 type text, then AltGr+q twice and AltGr+e [${build}]`);
  click(ix, iy); await sleep(0.8);
  log('type Hello World 123!'); sh("xdotool type --delay 120 'Hello World 123!'"); await sleep(0.5); kc('36:t'); await sleep(1.0);
  log('AltGr+q, AltGr+q, AltGr+e'); kc('108:d', 's:0.15', '24:t', 's:0.15', '24:t', 's:0.15', '26:t', 's:0.15', '108:u'); await sleep(0.5); kc('36:t'); await sleep(1.0);
  log('Ctrl+x, Shift+x'); kc('37:d', 's:0.1', '53:t', 's:0.1', '37:u', 's:0.3', '50:d', 's:0.1', '53:t', 's:0.1', '50:u'); await sleep(0.5); kc('36:t'); await sleep(1.5);
  shot(`${build}-typed`);
}
// back: 'click' = click in the session (a mouse down, on which the peer releases modifiers the event
// does not carry); 'activate' = Chrome activated as by Alt+Tab, pointer moved in, no click.
for (const [name, code, back, n] of (process.env.ONLY_B ? [['B Right Alt (Left Alt tapped as AltGraph)', 108, 'keys', reps]] : process.env.ONLY_A3 ? [['A3 AltGr', 108, 'keys', reps], ['A0k Left Alt', 64, 'keys', 1]] :
    [['A2 AltGr', 108, 'activate', reps], ['A1 AltGr', 108, 'click', 2], ['A0 Left Alt', 64, 'activate', 1]])) {
  for (let r = 1; r <= n; r++) {
    log(`== ${name} held, focus leaves, released in the local xterm, back by ${back} [${build} r${r}]`);
    click(ix, iy); await sleep(0.8);
    log(`${code} down`); kc(`${code}:d`); await sleep(0.8);
    // lv3:lalt_switch: Left Alt reports AltGraph, Right Alt stays Alt.
    if (name.startsWith('B ')) { log('64 tap (AltGraph)'); kc('64:t'); await sleep(0.6); }
    // openbox ignores a click with Mod5 (AltGr) held; GNOME and KDE focus on click, so activate the xterm too.
    log('pointer out, click local xterm'); move(ox, oy); await sleep(0.6); click(ox, oy);
    sh('xdotool windowactivate --sync $(xdotool search --classname xterm | head -1)'); await sleep(0.6);
    log(`focus: ${sh('xdotool getwindowfocus getwindowname').startsWith('root@') ? 'local xterm' : 'other'}`);
    log(`${code} up (local xterm)`); kc(`${code}:u`); await sleep(0.6);
    if (back === 'click') { log('back: click in session'); click(ix, iy); }
    else if (back === 'keys') { log('back: activate Chrome as by Alt+Tab, pointer stays outside'); sh(`xdotool windowactivate --sync ${chrome()}`); }
    else { log('back: activate Chrome, pointer in, no click'); sh(`xdotool windowactivate --sync ${chrome()}`); await sleep(0.3); move(ix, iy); }
    await sleep(1.0);
    log('tap q'); kc('24:t'); await sleep(1.5);
    shot(`${build}-${name.split(' ')[0]}-r${r}`);
    log('cleanup: tap the key in session, Return'); click(ix, iy); await sleep(0.4); kc(`${code}:t`); await sleep(0.4); kc('36:t'); await sleep(1.5);
  }
}
log(`== done ${build}`);
await browser.close(); srv.kill();
