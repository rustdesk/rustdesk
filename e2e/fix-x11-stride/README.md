# x11-stride e2e (real Xorg, depth 16 and 24, odd widths)

Harness for the commit "fix(linux): size the X11 capture segment for padded rows" in PR #17760. It ran on a
Linux build host under rootless podman, in a private podman root (`p.sh`, everything under `~/rt-x11s`).

- `Containerfile`: ubuntu:24.04 with a real Xorg (xfree86 DDX + xserver-xorg-video-dummy) for the host, Xvfb
  for the controller, and a RustDesk deb from `dl/` (`x11s-m`: master nightly deb, `x11s-f`: PR CI deb).
- `Containerfile.lib`: `x11s-f` with `librustdesk.so` replaced by a debug build of a branch head
  (`x11s-b`: the PR head before the commit, `x11s-n`: with the commit).
- `xorg.sh W H [W2 H2]`: Xorg on :99 at `DEPTH` (default 16) with hand-written modelines of exactly those sizes.
- `host.sh`: dbus, the colour-bar pattern (`pattern.py`), openbox, RustDesk `--server` (direct IP access,
  random password per run).
- `ctl.sh`: Flutter controller automation (connect, toolbar clicks, Save as / Copy, clipboard, window shots).
- `plan.sh V DEPTH W H [W2 H2]`: video check (`video.py`), Take screenshot -> Save as and -> Copy, each compared
  pixel by pixel (`imgcmp.py`) with an `xwd -root` dump converted by `xwd2png.py`; with `W2 H2`, an xrandr
  switch while connected and back. Logs the capture segment sizes from `ipcs -m`.
- `ab.sh "m f b n" [rounds]`: the matrix (depth 16 1023x768; depth 16 1280x800 -> 1023x768 -> back;
  depth 24 1023x768).
