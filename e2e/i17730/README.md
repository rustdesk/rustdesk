# #17730 e2e harness: Right Alt release record, Windows/macOS controllers (Input source 2) -> Linux peer

- Peer (ovh-da1, private podman root `~/rd-e2e-ralt`): `peer/Containerfile` (ubuntu:24.04 + nightly deb), run with
  `-p 31218:31218`, then `peer/start.sh`: Xvfb :97, openbox (`rc.xml`: A-a, A-b, A-Left click log to /work/peer-hotkeys.log),
  xterm, `keystate.py` (XQueryKeymap every 20 ms -> /work/keystate.log), `--server` with direct-server on 31218.
  Fake `loginctl` (session c1, x11, :97) copied to /usr/bin as root.
- Controllers: `.github/workflows/e2e-17730-ctl.yml` (branch e2e/ralt-release, trigger e2e/ralt/RUN), matrix os x build,
  `max-parallel: 1` because all jobs share one peer. `handoff.sh <run> <os>-<build>` pushes "ip:port\npw" RSA-encrypted;
  outputs come back AES (raw -K/-iv, LibreSSL-safe) with the key RSA-wrapped to `pub.pem`: `getout.sh <run> <job>`.
- macOS driver: `ev.swift` (HID-level CGEvents from the job shell work on macos-15 without TCC setup; Option keys must be
  posted as flagsChanged with device bits 0x20/0x40 + maskAlternate). Input leaves by moving the pointer to the menu bar.
- Windows driver: `win.ps1` (keybd_event by scan code; Right Alt = 0x38 extended). Input leaves by clicking Notepad.
  PowerShell variables are case-insensitive: a `$K` table and a `$k` parameter are the same variable.
- Fix builds: `.github/workflows/e2e-17730-build.yml` on a branch = fix commit + this file, bridge from the nightly run.
- `merge.py timeline keystate hotkeys` interleaves controller steps and peer events by UTC time.
- Result: master leaves Left Alt held (macOS until Left Option is pressed again; Windows until the next key, Flutter
  syncs it); return click lands as Alt+click on Windows.
