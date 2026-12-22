# r17407 follow-ups (#17760): Linux retest harness

Runs on the maintainers' Linux test host (Ubuntu 24.04, rootless podman 4.9). Everything lives under
`~/rt-linux` with one private podman root (`shot16/p.sh`, linked as `~/rt-linux/p.sh`), so `rm -rf ~/rt-linux`
(after `p.sh system reset -f`) removes it all. Debs go to `~/rt-linux/dl/`.

- `shot16/` (new, S1 on a real X server): the host runs a real Xorg 21.1 (xfree86 DDX, `xserver-xorg-video-dummy`,
  `DefaultDepth 16`, one hand-written modeline, `xorg.sh <w> <h>`) as container root, the pattern from
  `pattern.py`, and `rustdesk --server` as uid 1000. The controller is the deb's Flutter client on Xvfb, driven
  with xdotool (positions from `refs/e2e/fix-shot-harness`, `ctl.sh`), with the fake `zenity` answering Save As.
  `plan.sh <m|f> <w> <h>` checks the video (`video.py`), then Take screenshot -> Save as and -> Copy to clipboard,
  each compared pixel by pixel with an `xwd -root` dump expanded by bit replication (`xwd2png.py`, `imgcmp.py`).
  `ab.sh [rounds]` runs master then PR at 1280x800 and 1023x768. `shmprobe.py` repeats the X11 capturer's
  MIT-SHM GetImage with the capturer's segment size and with the padded size.
  Images: `p.sh build --build-arg DEB=<deb> -t rtl-shot-<m|f> -f shot16/Containerfile .` (context `~/rt-linux`).
- `fixlinux/`: `refs/e2e/fix-linux-lan-x11-harness` (0ff33731) with `D` moved to `~/rt-linux/fixlinux` and
  `p.sh` pointing at the shared root. Image from the PR CI deb:
  `p.sh build --build-arg DEB=pr-72d669d8.deb -t fixlinux-rt-prdeb -f e2e/fix-linux/Containerfile .`;
  then `bash h/l1.sh prdeb` and `bash h/l3.sh prdeb`.
- `decomp/`: `refs/e2e/fix-decomp-harness` (129daa00) with `D` moved to `~/rt-linux/decomp`. Image
  `fixdecomp-prdeb` from the PR CI deb (`rustdesk.deb` in the context); then `h/l4.sh`, `h/legit.sh`,
  `h/big.sh` (default and `IMG_W=7680 IMG_H=4320 NOISE=1`) and `SIZE=1048576 h/svg.sh`.
