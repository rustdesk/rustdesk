#!/bin/bash
# handoff.sh RUN_ID VARIANT...: send the server address to each job (encrypted to its key), then fetch
# its encrypted credentials and start the Linux controller for it on ovh-da1.
set -euo pipefail
RUN=$1; shift
K=$(cd "$(dirname "$0")" && pwd); X=$HOME/rd-fixes/rt-win-x; R=rustdesk/rustdesk
OAEP=(-pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256)
art() { gh api "repos/$R/actions/runs/$RUN/artifacts?name=$1" --jq '.artifacts[0].id // empty'; }
fetch() {  # name dir
  local id="" i
  for i in $(seq 1 720); do id=$(art "$1" || true); [ -n "$id" ] && break; sleep 15; done
  [ -n "$id" ] || { echo "no artifact $1"; exit 1; }
  mkdir -p "$2"; gh api "repos/$R/actions/artifacts/$id/zip" > "$2/a.zip"; (cd "$2" && unzip -oq a.zip && rm a.zip)
}
IP=$(ssh ovh-da1 cat rt-win/srv/ip.txt); KEY=$(ssh ovh-da1 cat rt-win/srv/amd64/id_ed25519.pub)
for V in "$@"; do
  T=$K/run-$RUN-$V; mkdir -p "$T"
  fetch "pub-$V" "$T"
  printf '%s\n%s\n' "$IP" "$KEY" > "$T/srv.txt"
  test "$(wc -l < "$T/srv.txt")" -eq 2
  openssl pkeyutl -encrypt -pubin -inkey "$T/pub.pem" "${OAEP[@]}" -in "$T/srv.txt" -out "$T/srv.bin"
  base64 < "$T/srv.bin" | tr -d '\n' > "$X/e2e/secret-$RUN-$V.b64"
  test -s "$X/e2e/secret-$RUN-$V.b64"
  rm -f "$T/srv.txt"
  (cd "$X" && git add "e2e/secret-$RUN-$V.b64" && git -c user.name=RustDesk -c user.email=71636191+rustdesk@users.noreply.github.com commit -qm "e2e: server address for run $RUN $V (encrypted)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" -m "Claude-Session: https://claude.ai/code/session_01JAxkkkfvhEPKVg85ZHovfs" && git push -q origin HEAD:refs/heads/e2e/rt-win-x)
  echo "$(date -u +%T) secret pushed for $V"
done
for V in "$@"; do
  T=$K/run-$RUN-$V
  fetch "cred-$V" "$T"
  base64 -d < "$T/cred.b64" > "$T/cred.bin"
  openssl pkeyutl -decrypt -inkey "$K/me.key" "${OAEP[@]}" -in "$T/cred.bin" -out "$T/cred.txt"
  test "$(grep -c . "$T/cred.txt")" -eq 2
  ID=$(sed -n 1p "$T/cred.txt"); PW=$(sed -n 2p "$T/cred.txt")
  ssh ovh-da1 "rt-win/h/x.sh start $V '$ID' '$PW'"
  echo "$(date -u +%T) controller started for $V"
done
