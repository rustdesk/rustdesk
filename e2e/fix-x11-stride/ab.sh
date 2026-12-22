#!/bin/bash
# ab.sh <variants> [rounds]: the x11-stride matrix for each variant (e.g. "m f b n"): depth 16 at 1023x768, depth 16
# at 1280x800 with a switch to 1023x768 and back, depth 24 at 1023x768. Containers are removed at the end.
cd ~/rt-x11s
echo "AB start $(date -u +%FT%TZ) variants: $1"
for r in $(seq 1 ${2:-1}); do
  for v in $1; do
    ./x11s/plan.sh $v 16 1023 768
    ./x11s/plan.sh $v 16 1280 800 1023 768
    ./x11s/plan.sh $v 24 1023 768
  done
done
for n in host ctl; do ./p.sh ps -aq --filter "name=^x11s-$n\$" | xargs -r ./p.sh rm -f -t 0 >/dev/null; done
echo "AB end $(date -u +%FT%TZ)"
