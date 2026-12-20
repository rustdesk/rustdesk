#!/bin/bash
# $1 = directory to take out, $2 = output name. Public repository: redact 9-10 digit numbers (IDs) and
# $RD_PW, then encrypt (AES-256-CBC, raw key and IV) with the key wrapped by RSA-OAEP-SHA256 for
# e2e/stuck/pub.pem. Writes $2.enc and $2.key next to the current directory's pack/ folder.
set -euo pipefail
D=$1
N=$2
PUB=$(cd "$(dirname "$0")" && pwd)/pub.pem
mkdir -p "$D"
find "$D" -type f \( -name '*.txt' -o -name '*.log' -o -name '*.json' -o -name '*.md' \) | while read -r f; do
    perl -pi -e 's/\b\d{9,10}\b/<id>/g' "$f"
    if [ -n "${RD_PW:-}" ]; then RD_PW="$RD_PW" perl -pi -e 's/\Q$ENV{RD_PW}\E/<pw>/g' "$f"; fi
done
mkdir -p pack
tar -czf pack/x.tgz -C "$D" .
KEY=$(openssl rand -hex 32)
IV=$(openssl rand -hex 16)
openssl enc -aes-256-cbc -K "$KEY" -iv "$IV" -in pack/x.tgz -out "pack/$N.enc"
printf '%s %s\n' "$KEY" "$IV" > pack/k.txt
openssl pkeyutl -encrypt -pubin -inkey "$PUB" -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 \
    -pkeyopt rsa_mgf1_md:sha256 -in pack/k.txt -out "pack/$N.key"
rm -f pack/k.txt pack/x.tgz
ls -l pack
