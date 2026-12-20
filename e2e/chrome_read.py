"""Pastes with Chrome's async clipboard API and writes the decoded image/png as RGBA."""
import base64
import os
import struct
import sys

from playwright.sync_api import sync_playwright

HTML = """<button id=b style="width:300px;height:200px">paste</button><script>
document.getElementById('b').onclick = async () => {
  try {
    const items = await navigator.clipboard.read();
    for (const it of items) {
      if (it.types.includes('image/png')) {
        const bmp = await createImageBitmap(await it.getType('image/png'), {premultiplyAlpha: 'none', colorSpaceConversion: 'none'});
        const c = document.createElement('canvas'); c.width = bmp.width; c.height = bmp.height;
        const g = c.getContext('2d'); g.drawImage(bmp, 0, 0);
        const d = g.getImageData(0, 0, bmp.width, bmp.height).data;
        let s = ''; for (let i = 0; i < d.length; i += 8192) s += String.fromCharCode.apply(null, d.subarray(i, i + 8192));
        window.done = {types: it.types.join('+'), w: bmp.width, h: bmp.height, px: btoa(s)};
        return;
      }
    }
    window.done = {types: items.map(i => i.types.join('+')).join(' ')};
  } catch (e) { window.done = {error: '' + e}; }
};
</script>"""

with sync_playwright() as p:
    chrome = os.path.exists(r"C:\Program Files\Google\Chrome\Application\chrome.exe")
    channel = "chrome" if chrome else "msedge"
    browser = p.chromium.launch(channel=channel, headless=False)
    ctx = browser.new_context(permissions=["clipboard-read", "clipboard-write"])
    page = ctx.new_page()
    page.route("https://clip.test/", lambda r: r.fulfill(body=HTML, content_type="text/html"))
    page.goto("https://clip.test/")
    page.bring_to_front()
    page.click("#b")
    page.wait_for_function("window.done !== undefined", timeout=20000)
    r = page.evaluate("window.done")
    browser.close()
if "px" in r:
    with open(sys.argv[1], "wb") as f:
        f.write(b"RGBA" + struct.pack("<II", r["w"], r["h"]) + base64.b64decode(r["px"]))
    print(f"{channel} {r['types']} {r['w']}x{r['h']}")
else:
    print(channel, r)
