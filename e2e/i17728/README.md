# #17728 e2e harness: both Win keys, Linux controller -> Windows and Linux peers

Builds on refs/e2e/i17462-harness (7ac7c85): same controller container, `kc.py`, `rc.xml`, `sway.conf`, `vk/`.
- master = official nightly .deb (built from the PR base); fix = the same .deb with `lib/libapp.so` from the PR head
  (Flutter 3.24.5 overlay build). Ship `~/.pub-cache/git` as a whole tarball: a bsdtar `-T list` plus `git` dropped the
  checkouts' `.git/pub-packages` and `pub get --offline` failed.
- Windows peer: `.github/workflows/e2e-17728-peer.yml` (nightly, WH_KEYBOARD_LL log), `handoff.sh <run> nightly`.
  Logs: Git-bash openssl strips the trailing `\r\n` of `k.txt` from the `-pass file:` password; decrypt with
  `pbkdf2_hmac('sha256', first_line_without_CR, salt, 10000, 48)` and `openssl enc -d -K -iv -nosalt`.
- Linux peer: container `lpeer` from the controller image + xterm, fake `peer/loginctl` (session c1, x11, Display :97),
  openbox `peer/rc.xml` logs W-a/W-b to `/work/peer-hotkeys.log`, `peer/keys.py` prints keys held (XQueryKeymap).
- `plan.sh nightly both-<build>`: B1/B2 (X11 map x3, legacy x2), WB1/WB2 (Wayland x2), smoke S1/S1R/S5/S7/S10/W5.
  `plan.sh linux lin-<build>`: LB1/LB2 map and legacy x2, peer key state after typing and after cleanup.
- `seg3.py steps.log mon.log [regex]` splits the Windows key log by scenario.
- Result: on Windows the held Win key did not change typing (Explorer ignored a/b); on the Linux peer it held Super and
  fired W-a/W-b. Use a Linux peer to show a stuck modifier.
