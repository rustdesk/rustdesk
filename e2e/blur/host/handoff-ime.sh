#!/bin/bash
# handoff-ime.sh <run_id>: send the ovh-da1 Linux peer's address and password to the IME controller runner.
set -euo pipefail
RUN=$1; JOB=win
S=/private/tmp/claude-501/s/146750661903/scratchpad
W=$S/ime-h-$RUN; mkdir -p $W; cd $W
for i in $(seq 1 1080); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$JOB" && break
  sleep 10
done
/bin/rm -rf pub && gh run download $RUN -R rustdesk/rustdesk -n pub-$JOB -D pub
ssh ovh-da1 'printf "%s:31218\n%s\n" "$(cat ~/rd-e2e-blur/srv/ip.txt)" "$(cut -d" " -f2 ~/rd-e2e-blur/work/cred-linux.txt)"' > s.txt
test "$(wc -l < s.txt | tr -d ' ')" = 2
openssl pkeyutl -encrypt -pubin -inkey pub/pub.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in s.txt | base64 > secret.b64
/bin/rm -f s.txt; test -s secret.b64
cd $S/wt-ime
cp $W/secret.b64 e2e/ime/secret-$RUN-$JOB.b64
git add e2e/ime/secret-$RUN-$JOB.b64 2>/dev/null
git -c user.name=rustdesk -c user.email=71636191+rustdesk@users.noreply.github.com commit -q -m "secret" 2>/dev/null
git push -q git@github.com-rustdesk:rustdesk/rustdesk.git HEAD:e2e/ime-shift 2>&1 | grep -v 'non-monotonic\|^remote:' || true
git ls-remote git@github.com-rustdesk:rustdesk/rustdesk.git e2e/ime-shift 2>/dev/null | grep -q "$(git rev-parse HEAD 2>/dev/null)" && echo "secret pushed"
