# Post-merge keyboard smoke e2e (master 65131e611, 2026-12-20)

Combined check of the merged key-release batch #17681 #17692 #17694 #17695 #17702 #17465 #17730 #17728 #17733.
Nightly 7e4f03952 differs from 65131e611 only in flutter/lib/models/input_model.dart, so hosts used nightly assets and
only controllers needed a 65131e611 build. No web-js code here (private); the web build stays local and on the test host.

- `linux/`: test host (ovh-da1) side. Image `Containerfile` = master CI deb + X11 + sway + `vk/vkbd`; containers `ctl`
  (Linux controller, Xvfb :89 / headless sway, Input source 2) and `lpeer` (Linux peer, Xvfb :87, `peer/typed.py` xterm,
  `peer/keystate.py`, openbox hotkey log), both `--network host --userns=keep-id`; private OSS hbbs/hbbr 1.1.16 on 3111x.
  `plan.sh <linux|nightly> <x11-map|x11-legacy|wl|init>`, probes `probe*.sh` (Shift timing, held letters, 1.5.5 as `base`).
  `seglin.py <dir>` (Linux peer) and `segwin.py steps mon` (Windows peer LL-hook log) split results per `== ` scenario.
- `workflows/e2e-smoke-peer.yml`: Windows peer (nightly) for the Linux controller, `linux/handoff.sh <run> nightly`.
- `workflows/e2e-smoke-build.yml`: Windows/macOS controller build of the branch tree (bridge from the master CI run).
- `../../.github/workflows/e2e-smoke-ctl.yml` + `win.ps1` / `mac.sh` / `ev.swift`: Windows/macOS controllers (KeyEvent
  path) vs the Linux peer over direct IP; `linux/handoff-ctl.sh`, `linux/getout.sh`.
- `web/`: web client (Input source 2) vs the Linux peer, `runweb.sh` (TA3 = typing + A3, B, A).

Result: every release case passed on every path. Pre-existing (also 1.5.5): Linux controller -> Windows peer, Shift and
the next key reorder at a ~0 ms gap (`1↓ LShift↓ LShift↑ 1↑`), none at >= 5 ms.
