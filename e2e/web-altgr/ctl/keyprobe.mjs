import { chromium } from '/drv/node_modules/playwright-core/index.mjs';
import { execSync } from 'child_process';
const env = { ...process.env, DISPLAY: ':98' };
const sh = (c) => execSync(c, { env }).toString().trim();
const t = () => new Date().toISOString().slice(11, 23);
const sleep = (s) => new Promise(r => setTimeout(r, s * 1000));
const browser = await chromium.launch({ executablePath: '/usr/bin/google-chrome', headless: false, env,
  args: ['--no-sandbox', '--window-position=0,0', '--window-size=960,880', '--no-first-run'] });
const page = await (await browser.newContext({ viewport: null })).newPage();
page.on('console', m => console.log(t(), 'PAGE', m.text()));
await page.setContent(`<body style="height:800px">probe<script>
for (const ty of ['keydown','keyup']) addEventListener(ty, e => console.log(ty, e.code, e.key, 'focus=' + document.hasFocus()), true);
addEventListener('blur', () => console.log('window blur')); addEventListener('focus', () => console.log('window focus'));
</script></body>`);
const step = (s) => console.log(t(), 'STEP', s);
sh('xdotool mousemove 330 400 click 1'); await sleep(0.8);
step('108 down'); sh('python3 /work/kc.py 108:d'); await sleep(0.6);
step('click local xterm'); sh('xdotool mousemove 1100 300 click 1'); sh('xdotool windowactivate --sync $(xdotool search --classname xterm | head -1)'); await sleep(0.8);
step('focus=' + sh('xdotool getwindowfocus getwindowname'));
step('108 up'); sh('python3 /work/kc.py 108:u'); await sleep(0.6);
step('type x in xterm'); sh('python3 /work/kc.py 53:t'); await sleep(0.6);
step('click back'); sh('xdotool mousemove 330 400 click 1'); await sleep(0.8);
await browser.close();
