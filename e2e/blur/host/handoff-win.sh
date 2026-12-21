#!/bin/bash
# handoff-win.sh <run_id>: send hbbs address+key to the Windows peer runner, fetch its id/password into ovh-da1.
set -euo pipefail
RUN=$1; PEER=${2:-v145}
S=/private/tmp/claude-501/s/146750661903/scratchpad
W=$S/blur-h-$RUN; mkdir -p $W; cd $W
for i in $(seq 1 1080); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$PEER" && break
  sleep 10
done
/bin/rm -rf pub && gh run download $RUN -R rustdesk/rustdesk -n pub-$PEER -D pub
ssh ovh-da1 'printf "%s:31116\n%s\n" "$(cat ~/rd-e2e-blur/srv/ip.txt)" "$(cat ~/rd-e2e-blur/srv/amd64/id_ed25519.pub)"' > s.txt
test "$(wc -l < s.txt | tr -d ' ')" = 2
# The workflow appends :31116 itself? It writes '${ip}:31116', so send the bare IP.
sed -i '1s/:31116$//' s.txt
openssl pkeyutl -encrypt -pubin -inkey pub/runner-pub.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in s.txt | base64 > secret.b64
/bin/rm -f s.txt; test -s secret.b64
cd $S/wt-blur-e2e
cp $W/secret.b64 secret-$RUN-$PEER.b64
git add secret-$RUN-$PEER.b64
git -c user.name=rustdesk -c user.email=71636191+rustdesk@users.noreply.github.com commit -q -m "secret $PEER"
for i in 1 2 3 4 5; do
  git pull -q --rebase git@github.com-rustdesk:rustdesk/rustdesk.git e2e/linux-blur 2>/dev/null || true
  git push -q git@github.com-rustdesk:rustdesk/rustdesk.git HEAD:e2e/linux-blur 2>&1 | grep -v '^remote:' || true
  git ls-remote git@github.com-rustdesk:rustdesk/rustdesk.git e2e/linux-blur | grep -q "$(git rev-parse HEAD)" && break
  sleep 3
done
echo "secret pushed"
cd $W
for i in $(seq 1 360); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "cred-$PEER" && break
  sleep 10
done
/bin/rm -rf cred && gh run download $RUN -R rustdesk/rustdesk -n cred-$PEER -D cred
base64 -d < cred/cred.b64 | openssl pkeyutl -decrypt -inkey $S/blur-keys/priv.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 > cred.txt
chmod 600 cred.txt
test "$(awk '{print NF}' cred.txt)" = 2
ssh ovh-da1 "umask 077; cat > ~/rd-e2e-blur/work/cred-$PEER.txt" < cred.txt
/bin/rm -f cred.txt
echo "cred delivered (id length $(ssh ovh-da1 "awk '{print length(\$1)}' ~/rd-e2e-blur/work/cred-$PEER.txt"))"
