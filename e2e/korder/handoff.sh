#!/bin/bash
# handoff.sh <run> <job>: wait for the runner's key, then commit the peer address and password to it,
# RSA-OAEP encrypted, through the contents API (the file matches no workflow trigger).
set -euo pipefail
RUN=$1; JOB=$2; D=${WORKDIR:?}
W=$D/h-$RUN-$JOB; mkdir -p "$W"; cd "$W"
for i in $(seq 1 1080); do
  gh api "repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts" --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$JOB" && break
  sleep 10
done
rm -rf pub && gh run download "$RUN" -R rustdesk/rustdesk -n "pub-$JOB" -D pub
H=${HOST_IP:-$(ssh -G ovh-da1 | awk '/^hostname /{print $2}')}
H=$(python3 -c 'import socket,sys; print(socket.gethostbyname(sys.argv[1]))' "$H")
PW=$(ssh ovh-da1 "cut -d' ' -f2 ~/rd-e2e-blur/work/cred-linux.txt")
printf '%s:31218\n%s\n' "$H" "$PW" > s.txt
test "$(wc -l < s.txt | tr -d ' ')" = 2
openssl pkeyutl -encrypt -pubin -inkey pub/pub.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in s.txt | base64 > secret.b64
/bin/rm -f s.txt; test -s secret.b64
gh api -X PUT "repos/rustdesk/rustdesk/contents/e2e/korder/secret-$RUN-$JOB.b64" -f message="secret $JOB" -f branch=e2e/is2raw \
  -f content="$(base64 < secret.b64 | tr -d '\n')" --jq .commit.sha >/dev/null
echo "secret pushed for $JOB"
