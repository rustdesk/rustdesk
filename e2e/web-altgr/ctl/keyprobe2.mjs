import { chromium } from '/drv/node_modules/playwright-core/index.mjs';
import { execSync } from 'child_process';
const env = { ...process.env, DISPLAY: ':98' };
const sh = (c) => execSync(c, { env }).toString().trim();
const sleep = (s) => new Promise(r => setTimeout(r, s * 1000));
const browser = await chromium.launch({ executablePath: '/usr/bin/google-chrome', headless: false, env,
  args: ['--no-sandbox', '--window-position=0,0', '--window-size=960,880', '--no-first-run'] });
const page = await (await browser.newContext({ viewport: null })).newPage();
page.on('console', m => console.log('PAGE', m.text()));
await page.setContent(`<body style="height:800px">probe<script>
for (const ty of ['keydown','keyup']) addEventListener(ty, e => { console.log(ty, e.code, e.key); e.preventDefault(); }, true);
</script></body>`);
sh('xdotool mousemove 330 400 click 1'); await sleep(0.8);
console.log('STEP layout ' + sh("setxkbmap -query | tr '\\n' ' '"));
for (const k of ['108:d', '64:d', '64:u', '108:u']) { console.log('STEP ' + k); sh('python3 /work/kc.py ' + k); await sleep(0.4); }
await browser.close();
