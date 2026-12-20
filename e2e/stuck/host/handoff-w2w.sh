#!/bin/bash
# handoff-w2w.sh <run>: wait for both jobs' keys, push each the relay address, relay key, a fresh peer ID and password.
set -euo pipefail
RUN=$1
D=${WORKDIR:?}
W=$D/h-$RUN-w2w; mkdir -p "$W"; cd "$W"
for job in wpeer wctl; do
  for i in $(seq 1 1080); do
    gh api "repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts" --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$job" && break
    sleep 10
  done
  rm -rf "pub-$job" && gh run download "$RUN" -R rustdesk/rustdesk -n "pub-$job" -D "pub-$job"
done
KEY=$(ssh ovh-da1 'cat ~/rd-e2e-stuck/srv/amd64/id_ed25519.pub')
ID=$(python3 -c 'import secrets; print(secrets.choice("123456789") + "".join(secrets.choice("0123456789") for _ in range(8)))')
PW=Rd$(openssl rand -hex 8)
printf '%s\n%s\n%s\n%s\n' "${HOST_IP:?}" "$KEY" "$ID" "$PW" > s.txt
test "$(wc -l < s.txt | tr -d ' ')" = 4
cd "$D/repo"
for job in wpeer wctl; do
  openssl pkeyutl -encrypt -pubin -inkey "$W/pub-$job/pub.pem" -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in "$W/s.txt" | base64 > "e2e/stuck/secret-$RUN-$job.b64"
  test -s "e2e/stuck/secret-$RUN-$job.b64"
  git add "e2e/stuck/secret-$RUN-$job.b64"
done
/bin/rm -f "$W/s.txt"
git -c user.name=rustdesk -c user.email=71636191+rustdesk@users.noreply.github.com commit -q -m "secret w2w"
for i in 1 2 3 4 5; do
  git pull -q --rebase git@github.com-rustdesk:rustdesk/rustdesk.git e2e/stuck-repro 2>/dev/null || true
  git push -q git@github.com-rustdesk:rustdesk/rustdesk.git HEAD:e2e/stuck-repro 2>&1 | grep -v '^remote:' || true
  git ls-remote git@github.com-rustdesk:rustdesk/rustdesk.git e2e/stuck-repro | grep -q "$(git rev-parse HEAD)" && break
  sleep 3
done
echo "secrets pushed for wpeer and wctl"
