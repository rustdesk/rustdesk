# r17407 Linux follow-ups e2e (L1 LAN discovery replies, L3 X11 display fallback)

Runs on a Linux podman host (ovh-da1), everything under `~/rt-linux/fixlinux` (private podman root via `p.sh`).

- master image: `p.sh build --build-arg DEB=master-nightly.deb -t fixlinux-rt-master -f e2e/fix-linux/Containerfile .`
  (nightly deb of run 50699406314, master 0d0ed8b3e; sha256 594c6435...a5a00e; lan.rs/linux.rs unchanged up to 51e32937).
- PR image: debug `librustdesk.so` of the branch head (`cargo +1.75 build --lib --features flutter,linux-pkg-config`
  in `build/Containerfile`, with the nightly's bridge-artifact `src/bridge_generated*.rs`), stripped, overlaid on the
  master image: `p.sh build --build-arg LIB=<lib in dl/> -t fixlinux-rt-pr -f e2e/fix-linux/Containerfile.overlay .`
- `bash h/l1.sh <master|pr>`: responder + router + 4 pingers on 4 internal networks, `lanping.py` per case, the
  enable-lan-discovery toggle, then the real Flutter UI discoverer (`l1-disc.sh`) printing what it saved.
- `bash h/l3.sh <master|pr> [cases]`: one container per case (A-I in `l3-host.sh`), root `--service`, fake logind,
  `x11probe.py` logs in to the session user's `--server` and prints the captured display size
  (root 1024x768, bob 1600x900, the session user's own 1280x720).
