#!/bin/bash
# ab.sh [rounds]: S1 retest, master then PR, at 1280x800 and at the odd width 1023x768, on real Xorg depth 16.
# Work dirs stay in ~/rt-linux/shot16-work; containers are removed at the end.
cd ~/rt-linux
echo "AB start $(date -u +%FT%TZ)"
for r in $(seq 1 ${1:-1}); do
  for wh in "1280 800" "1023 768"; do
    ./shot16/plan.sh m $wh; ./shot16/plan.sh f $wh
  done
done
for n in host ctl; do ./p.sh ps -aq --filter "name=^rtl-$n\$" | xargs -r ./p.sh rm -f -t 0 >/dev/null; done
echo "AB end $(date -u +%FT%TZ)"
