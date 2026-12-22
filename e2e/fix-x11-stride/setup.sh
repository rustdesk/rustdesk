#!/bin/bash
# setup.sh <variant> <depth> <w> <h> [<w2> <h2>]: fresh x11s-host (real Xorg :99 at <depth>, <w>x<h>, with an
# optional second mode) and x11s-ctl (Flutter controller on Xvfb) from image x11s-<variant>, a new random password
# and a new work dir. Variants: m (master nightly deb), f (PR CI deb), b / n (PR CI deb + debug lib of the old /
# new branch head). Keep one ssh session open meanwhile: the ubuntu user has no linger.
V=$1; DEPTH=$2; W=$3; H=$4; W2=${5:-}; H2=${6:-}; D=~/rt-x11s; cd $D
for n in host ctl; do ./p.sh ps -aq --filter "name=^x11s-$n\$" | xargs -r ./p.sh rm -f -t 0 >/dev/null; done
R=x11s-work/$V-d$DEPTH-${W}x$H${W2:+-to-${W2}x$H2}-$(date -u +%H%M%S); mkdir -p $R/{host,ctl}; ln -sfn $R x11s-cur
python3 -c "import secrets;print(secrets.token_urlsafe(12))" > $R/pw.txt
for d in host ctl; do cp $R/pw.txt $R/$d/pw; done
./p.sh network exists x11s-net || ./p.sh network create --internal --subnet 10.89.47.0/24 x11s-net >/dev/null
run() { ./p.sh run -d --name x11s-$1 --hostname $1 --network x11s-net:ip=$2 --userns=keep-id --user 1000:1000 \
  --shm-size=512m -v $D/$R/$1:/work x11s-$V sleep infinity >/dev/null; }
run host 10.89.47.11; run ctl 10.89.47.20
cp x11s/xorg.sh x11s/host.sh x11s/pattern.py x11s/xwd2png.py x11s/imgcmp.py $R/host/
cp x11s/ctl.sh x11s/video.py x11s/imgcmp.py $R/ctl/
./p.sh exec --user root -e DEPTH=$DEPTH x11s-host bash /work/xorg.sh $W $H $W2 $H2 | tee -a $R/ctl/steps.log
./p.sh exec x11s-host /work/host.sh "XORG$DEPTH-$V" | tee -a $R/ctl/steps.log
./p.sh exec x11s-ctl /work/ctl.sh setup
echo "variant $V depth $DEPTH ${W}x$H: image $(./p.sh image inspect x11s-$V --format '{{.Id}}' | cut -c1-12), lib sha256 $(./p.sh run --rm x11s-$V sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16)" | tee -a $R/ctl/steps.log
