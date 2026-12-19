# #17728 follow-up e2e: lost right Win release vs a Windows peer after #17465 merged

Builds on refs/e2e/i17462-harness (7ac7c85) and refs/e2e/i17728-harness (f9333ce).
- `e2e-17728b-build.yml`: libapp.so per revision on ubuntu-24.04 with an `ubuntu:22.04` job container
  (the bare ubuntu-22.04 runner image failed apt with held broken packages), Flutter 3.24.5 tarball pinned by SHA-256,
  bridge dart files committed beside the workflow, dummy `target/release/liblibrustdesk.so`.
- ovh-da1 `setup.sh`: private podman root, OSS hbbs/hbbr 1.1.16 on 3111x run from the host (no unzip there: Python zipfile),
  controller image with the nightly deb and `/opt/{m,n,p}` copies whose `lib/libapp.so` is replaced per build.
- `ctl.sh` (from 7ac7c85) selects `/opt/$BUILD` for m|n|p. `plan2.sh init|all`: S1R map x3-4 + S1 + S1R legacy x2 per build.
- Windows peer: `e2e-17728b-peer.yml` (nightly only, controller public key embedded), `handoff.sh <run> nightly`,
  logs: pbkdf2 key from the first line of k.txt without CR, `openssl enc -d -K -iv -nosalt`. `seg3.py steps.log mon.log`.
- Result: without lastRSuperKeyEvent in _maskLostRawWinRelease Start opened 5/5; with it 0/6 (one run had RWin↑ 1 ms
  before the Ctrl tap, Start still closed); master 7c6e7b8af 0/5.
