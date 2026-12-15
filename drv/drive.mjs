// Runs one Web client session in the system Chrome: the web client's own bundle, driven through the
// same window.setByName calls the Flutter bridge (flutter/lib/web/bridge.dart) makes.
import { chromium } from "playwright-core";
const [url, id, rdpw, ospw, host, key, hold] = process.argv.slice(2);
const ts = () => new Date().toISOString().slice(11, 23);
const browser = await chromium.launch({ channel: "chrome", headless: true });
const page = await browser.newPage();
page.on("console", (m) => console.log(ts(), "console", m.text().slice(0, 400)));
page.on("pageerror", (e) => console.log(ts(), "pageerror", e.message));
await page.goto(url);
await page.waitForFunction(() => typeof window.setByName === "function" && typeof window.init === "function", null, { timeout: 60000 });
await page.evaluate(async () => { await window.init(); });
await page.evaluate(([host, key, id, ospw, autoLogin]) => {
  const s = (n, v) => window.setByName(n, JSON.stringify(v));
  s("option", { name: "custom-rendezvous-server", value: host });
  s("option", { name: "key", value: key });
  s("option:peer", { id, name: "auto-login", value: autoLogin });
  s("option:peer", { id, name: "os-password", value: ospw });
  s("option:peer", { id, name: "lock-after-session-end", value: true });
}, [host, key, id, ospw, process.env.AUTOLOGIN === "N" ? "" : "Y"]);
console.log(ts(), "peer options", await page.evaluate((id) => {
  const p = JSON.parse(localStorage.getItem("peers") || "{}")[id] || {};
  return JSON.stringify({ "auto-login": p["auto-login"], "lock-after-session-end": p["lock-after-session-end"], "os-password": p["os-password"] ? "<set>" : "" });
}, id));
await page.evaluate(([id, rdpw]) => {
  const r = window.setByName("session_add_sync", JSON.stringify({ id, password: rdpw, is_shared_password: false, login_method: "",
    isFileTransfer: false, isViewCamera: false, isTerminal: false }));
  console.log("session_add_sync ->", JSON.stringify(r));
  window.setByName("session_start", JSON.stringify({ id }));
}, [id, rdpw]);
console.log(ts(), "session started, holding", hold, "s");
const lockAt = Number(process.env.LOCK_AT || 0);
if (lockAt > 0) {
  await page.waitForTimeout(lockAt * 1000);
  await page.evaluate(() => window.setByName("lock_screen"));
  console.log(ts(), "lock_screen sent");
}
await page.waitForTimeout((Number(hold) - lockAt) * 1000);
await page.evaluate((id) => window.setByName("session_close", JSON.stringify({ id })), id);
console.log(ts(), "session closed");
await page.waitForTimeout(3000);
await browser.close();
