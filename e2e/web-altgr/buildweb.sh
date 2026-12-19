#!/bin/bash
S=${WORK:?}
export FLUTTER_344=$S/altgr/f344/flutter PATH=$S/altgr/f344/flutter/bin:$HOME/.local/node/bin:$PATH
for n in m f; do
  cd $S/wt-web-$n/flutter || exit 1
  echo "== $n $(git log -1 --format=%h 2>/dev/null) $(date -u +%T)"
  python3 ./web/js/flutter_build.py --base-href / > $S/altgr/build-$n.log 2>&1; echo "rc=$? $(date -u +%T)"
  ls build/web/main.dart.js* 2>/dev/null; git status --short 2>/dev/null | grep -v '^??' | head
done
echo BUILD-DONE
