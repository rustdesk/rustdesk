# Web client (Input source 2) AltGr release e2e, PR #17733

No web-js content here: the JavaScript core is a private repository; build and run it only locally and on the private test host.

- Web build: worktree per revision + `git archive` of the hbb_common commit into libs/hbb_common (protos) + web-js copied into
  flutter/web/js (`yarn install --frozen-lockfile && yarn build`, needs python `requests`), then `buildweb.sh`
  (Flutter 3.44.x via FLUTTER_344, `flutter_build.py --base-href /`; it leaves dialog.dart and connection_page.dart patched:
  `git checkout` them before moving the worktree). Serve build/web from the controller container (`drive.mjs`, port 38080).
- Origin: open `http://localhost:38080/`. localhost is the web client's development origin (no self-hosted licence/login gate;
  127.0.0.1 counts as self-hosted and shows a licence warning). Then set `custom-rendezvous-server` to the private OSS hbbs
  (`127.0.0.1:31116`, WebSocket on port+2) and `key`, plus `option:local input-source = Input source 2`; connect with
  `#/<id>?password=<pw>` + reload. Keyboard mode defaults to map (`getByName('option:session','keyboard_mode')`).
- The hash link sometimes leaves the client on its home page: no connection reaches the peer. `run7.sh` compares the peer's
  "Connection opened" count before/after and retries.
- Keys: XTest by keycode (`kc.py 108:d`), German layout on both sides (108 = AltGr). Openbox does not move focus on a click while
  Mod5 is held: add `xdotool windowactivate`. Chrome under `us` + `lv3:lalt_switch`: Left Alt = AltLeft/AltGraph,
  Right Alt = AltRight/Alt (scenario B). A real focus change means Chrome never sees the AltGr keyup (`keyprobe.mjs`).
- Peer: nightly deb `--server`, full-screen xterm running `typed.py` (logs each char), `keystate.py` (XQueryKeymap 20 ms).
  Clear the typed window via its pty (`printf '\033c' > /proc/<pid>/fd/1` target). `merge.py steps keystate typed <from>`.
- What heals a stuck AltGr on master: Flutter web pointer-event modifier sync (pointer over the page) and the peer's
  fix_modifiers on a mouse-down. Only a keyboard return with the pointer off the page (A3) types with AltGr held.
- Result: master A3 '@' 3/3; fix 'q' 3/3, released at pointer leave; A0/A1/A2/B same on both.
