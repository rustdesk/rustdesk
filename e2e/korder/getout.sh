#!/bin/bash
# getout.sh <run> <job>: download and decrypt out-<job> into $WORKDIR/res-<run>-<job>/
set -euo pipefail
RUN=$1; JOB=$2; D=${WORKDIR:?}
W=$D/res-$RUN-$JOB; /bin/rm -rf "$W"; mkdir -p "$W"; cd "$W"
gh run download "$RUN" -R rustdesk/rustdesk -n "out-$JOB" -D enc
base64 -d < enc/out.key | openssl pkeyutl -decrypt -inkey "$D/priv.pem" -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 > kiv.txt
K=$(sed -n 1p kiv.txt | tr -d '\r'); IV=$(sed -n 2p kiv.txt | tr -d '\r')
openssl enc -d -aes-256-cbc -K "$K" -iv "$IV" -in enc/out.enc | tar xzf -
/bin/rm -f kiv.txt; ls out
