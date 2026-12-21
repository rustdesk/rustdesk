#!/bin/bash
# ab.sh: one A/B run. Master image (fixshot-m: PR base CI deb) then fix image (fixshot-f: same deb, librustdesk.so of
# the branch head), each with fresh containers and a fresh password. Removes the containers at the end.
cd ~/fixshot-e2e
echo "AB start $(date -u +%FT%TZ)"
./setup.sh m; ./plan.sh c16; ./plan.sh c2; ./plan.sh c0
./setup.sh f; ./plan.sh c16; ./plan.sh c0; ./plan.sh c2
for n in hosta hostb hostc ctl; do ./p.sh rm -f -t 0 fixshot-$n >/dev/null 2>&1; done
echo "AB end $(date -u +%FT%TZ)"
