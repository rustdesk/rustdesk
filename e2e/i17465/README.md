# #17465 e2e harness: Linux controller (X11 openbox / headless sway) -> Windows peer

- `.github/workflows/e2e-17465-peer.yml`: windows-2022 matrix (nightly, official 1.2.3 pinned by SHA-256; image 20261207.648).
  Runner key pair -> `pub-<peer>` artifact; `handoff.sh <run> <peer>` pushes `secret-<run>-<peer>.b64`
  (server IP + hbbs key, RSA-OAEP-SHA256) and fetches `cred-<peer>` (peer id + password).
  WH_KEYBOARD_LL key + foreground log; push `stop-<peer>` to end; logs leave AES-encrypted (`out.enc` + RSA `out.key`).
  The workflow embeds the controller's public key: replace it per session.
- Controller: Ubuntu 24.04 rootless podman container, `ctl.sh` (X11, Xvfb :99 + openbox `rc.xml`, "Input source 2"),
  `wl.sh` (sway `sway.conf` + `vk/vkbd` virtual keyboard/pointer), `kc.py` raw XTest keycodes (remap cases),
  `plan.sh <peer> <section>` scenario blocks, `/work/build` selects master (/usr) or PR (/opt/pr) build.
- `seg.py steps.log mon.log` splits the peer key log by `== scenario` lines.
- Pitfalls: in pwsh `"...stop-$env:PEER?ref=..."` parses `$env:PEER?ref` as one variable (use bash or `$($env:PEER)`);
  Git-bash openssl does not convert `file:/c/...` inside `-pass` (use `file:C:/...`); macOS LibreSSL cannot
  `enc -d` OpenSSL 4.1's PBKDF2 output: derive key+IV with Python `hashlib.pbkdf2_hmac('sha256', pw, salt, 10000, 48)`
  and decrypt with `-K/-iv -nosalt`. The 1.2.3 peer starts with its own window in front: click Notepad through the session.
- Review follow-up 8fab6cf2c (Input source 1 / view-only guard): `plan.sh nightly is1-<build>` holds Super on the
  toolbar, picks "Input source 1" from the Keyboard menu, releases Super, crosses the image 4 times, then restores
  Input source 2 (menu rows: IS2 mode 129/153, IS1 mode 176/200, x = center+68). The toolbar starts collapsed
  (chevron at center+20, 45). `smoke-<build>` reruns S1/S5/S7/S10 map, S1 legacy and view-only.
  `pr2` = this PR's 0fca81c3b CI deb with `lib/libapp.so` replaced by one built from 9eacb57f0 (Flutter 3.24.5,
  `flutter pub get --enforce-lockfile --offline`: pub.dev answered 403 from the test host). `seg2.py steps mon lo hi`
  splits the peer log by every step line in a time window.
