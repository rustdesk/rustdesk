#!/bin/bash
# handoff.sh <run> <job>: wait for the runner's key, push it the peer address and password.
set -euo pipefail
RUN=$1; JOB=$2
D=${WORKDIR:?}
W=$D/h-$RUN-$JOB; mkdir -p "$W"; cd "$W"
for i in $(seq 1 1080); do
  gh api "repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts" --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$JOB" && break
  sleep 10
done
rm -rf pub && gh run download "$RUN" -R rustdesk/rustdesk -n "pub-$JOB" -D pub
PW=$(ssh ovh-da1 "awk '{print \$2}' ~/rd-e2e-stuck/work/cred-linux.txt")
printf '%s:31218\n%s\n' "${HOST_IP:?}" "$PW" > s.txt
test "$(wc -l < s.txt | tr -d ' ')" = 2
openssl pkeyutl -encrypt -pubin -inkey pub/pub.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in s.txt | base64 > secret.b64
/bin/rm -f s.txt; test -s secret.b64
cd "$D/repo"
cp "$W/secret.b64" "e2e/stuck/secret-$RUN-$JOB.b64"
git add "e2e/stuck/secret-$RUN-$JOB.b64"
git -c user.name=rustdesk -c user.email=71636191+rustdesk@users.noreply.github.com commit -q -m "secret $JOB"
for i in 1 2 3 4 5; do
  git pull -q --rebase git@github.com-rustdesk:rustdesk/rustdesk.git e2e/stuck-repro 2>/dev/null || true
  git push -q git@github.com-rustdesk:rustdesk/rustdesk.git HEAD:e2e/stuck-repro 2>&1 | grep -v '^remote:' || true
  git ls-remote git@github.com-rustdesk:rustdesk/rustdesk.git e2e/stuck-repro | grep -q "$(git rev-parse HEAD)" && break
  sleep 3
done
echo "secret pushed for $JOB"
