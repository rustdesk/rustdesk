#!/bin/bash
# handoff.sh <run_id> <peer>: send the server address+key to the runner, fetch its credentials.
set -euo pipefail
RUN=$1; PEER=$2
D=/private/tmp/claude-501/s/146750661903/scratchpad/e2e17465
W=$D/h-$RUN-$PEER; mkdir -p $W; cd $W
for i in $(seq 1 1080); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$PEER" && break
  sleep 10
done
rm -rf pub && gh run download $RUN -R rustdesk/rustdesk -n pub-$PEER -D pub
K=$(ssh ovh-da1 'cat ~/rd-e2e-17465/srv/id_ed25519.pub')
printf '%s\n%s\n' ${HOST_IP:?} "$K" > s.txt
test "$(wc -l < s.txt)" = 2
openssl pkeyutl -encrypt -pubin -inkey pub/runner-pub.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in s.txt | base64 > secret.b64
rm -f s.txt
test -s secret.b64
cd $D/repo
cp $W/secret.b64 secret-$RUN-$PEER.b64
git add secret-$RUN-$PEER.b64
git -c user.name=rustdesk -c user.email=info@rustdesk.com commit -q -m "secret $PEER"
for i in 1 2 3 4 5; do git pull -q --rebase git@github.com-rustdesk:rustdesk/rustdesk.git e2e/17465-windows-peer 2>/dev/null || true; git push -q git@github.com-rustdesk:rustdesk/rustdesk.git HEAD:e2e/17465-windows-peer 2>&1 | grep -v '^remote:' && true; git ls-remote git@github.com-rustdesk:rustdesk/rustdesk.git e2e/17465-windows-peer | grep -q "$(git rev-parse HEAD)" && break; sleep 3; done
echo "secret pushed for $PEER"
cd $W
for i in $(seq 1 360); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "cred-$PEER" && break
  sleep 10
done
rm -rf cred && gh run download $RUN -R rustdesk/rustdesk -n cred-$PEER -D cred
base64 -d < cred/cred.b64 | openssl pkeyutl -decrypt -inkey $D/priv.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 > cred.txt
chmod 600 cred.txt
test "$(awk '{print NF}' cred.txt)" = 2
ssh ovh-da1 "cat > ~/rd-e2e-17465/work/cred-$PEER.txt" < cred.txt
echo "cred delivered for $PEER (id length $(awk '{print length($1)}' cred.txt))"
