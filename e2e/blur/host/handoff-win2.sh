#!/bin/bash
# handoff-win2.sh <run_id>: send srv2 address+key to the Windows peer runner, fetch its id/password into ovh-da1.
set -euo pipefail
RUN=$1; PEER=v145; BR=e2e/linux-blur
K=~/rd-review-17754/blur-keys; W=~/rd-review-17754/h-$RUN; mkdir -p $W; cd $W
for i in $(seq 1 1080); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "pub-$PEER" && break
  sleep 10
done
rm -rf pub && gh run download $RUN -R rustdesk/rustdesk -n pub-$PEER -D pub
ssh ovh-da1 'printf "%s\n%s\n" "$(cat ~/rd-e2e-blur/srv2/ip.txt)" "$(cat ~/rd-e2e-blur/srv2/amd64/id_ed25519.pub)"' > s.txt
test "$(wc -l < s.txt | tr -d ' ')" = 2
openssl pkeyutl -encrypt -pubin -inkey pub/runner-pub.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 -in s.txt | base64 > secret.b64
rm -f s.txt; test -s secret.b64
gh api -X PUT repos/rustdesk/rustdesk/contents/secret-$RUN-$PEER.b64 -f message="secret $PEER" -f branch=$BR -f content="$(base64 < secret.b64 | tr -d '\n')" --jq .commit.sha >/dev/null
echo "secret pushed"
for i in $(seq 1 360); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "cred-$PEER" && break
  sleep 10
done
rm -rf cred && gh run download $RUN -R rustdesk/rustdesk -n cred-$PEER -D cred
base64 -d < cred/cred.b64 | openssl pkeyutl -decrypt -inkey $K/priv.pem -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 > cred.txt
chmod 600 cred.txt
test "$(awk '{print NF}' cred.txt)" = 2
ssh ovh-da1 "umask 077; cat > ~/rd-e2e-blur/work/cred-$PEER.txt" < cred.txt
rm -f cred.txt
echo "cred delivered (id length $(ssh ovh-da1 "awk '{print length(\$1)}' ~/rd-e2e-blur/work/cred-$PEER.txt"))"
