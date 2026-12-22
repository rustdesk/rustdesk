# Windows raw-key fix e2e (Input source 2 map mode): base = master a43ac7886 Dart, pr = this branch's fix

Plan in `win.ps1`: e0/c25/e15/c200 typing passes and a one-key-at-a-time sweep per build, IS1 control, translate and legacy on both builds.
The sections below are from the #17762 harness this one is based on.

# #17762 e2e: key order with Windows and macOS controllers (Input source 2) -> Linux peer

- Builds: `.github/workflows/e2e-korder-build.yml` (trigger `e2e/korder/BUILD`) builds this tree (pr), then
  swaps in master's `input_model.dart` and `model.dart` from `base/` and runs build.py again (base). Only the
  Dart snapshot differs. Bridge files come from #17754's Full Flutter CI (same FFI API).
- Peer: the Linux X11 peer container of `refs/e2e/key-order-harness` (`e2e/order/host`) on a test host, direct
  access on port 31218. `typed.py` logs what its terminal receives, `xi2log.py` what the server injects.
- Controllers: `.github/workflows/e2e-korder-ctl.yml` (trigger `e2e/korder/RUN`, set `BUILD_RUN`), one job per OS,
  `max-parallel: 1` (one peer). Each job alternates base and pr twice. A pass types `AbCd...Yz` + Return:
  burst, then 15 ms and 30 ms after every press and release. `win.ps1` uses keybd_event with scan codes,
  `kt.swift` HID-level CGEvents (Shift as flagsChanged with the left-Shift device bit).
- `handoff.sh <run> <job>` sends the peer address and password RSA-encrypted; `getout.sh <run> <job>` decrypts
  the outputs (timeline with UTC "== FT" marks). Score with `e2e/order/host/segft.py timeline typed.log <text>`.
