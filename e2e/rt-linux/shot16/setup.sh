#!/bin/bash
# setup.sh <m|f> <width> <height>: fresh rtl-host (real Xorg :99, depth 16, <width>x<height>) and rtl-ctl
# (Flutter controller on Xvfb) from image rtl-shot-<variant>, a new random password and a new work dir.
# Keep one ssh session open meanwhile (ssh ovh-da1 'sleep 21600'): the ubuntu user has no linger.
V=$1; W=$2; H=$3; D=~/rt-linux; cd $D
for n in host ctl; do ./p.sh ps -aq --filter "name=^rtl-$n\$" | xargs -r ./p.sh rm -f -t 0 >/dev/null; done
R=shot16-work/$V-${W}x$H-$(date -u +%H%M%S); mkdir -p $R/{host,ctl}; ln -sfn $R shot16-cur
python3 -c "import secrets;print(secrets.token_urlsafe(12))" > $R/pw.txt
for d in host ctl; do cp $R/pw.txt $R/$d/pw; done
./p.sh network exists rtl-net || ./p.sh network create --internal --subnet 10.89.47.0/24 rtl-net >/dev/null
run() { ./p.sh run -d --name rtl-$1 --hostname $1 --network rtl-net:ip=$2 --userns=keep-id --user 1000:1000 \
  --shm-size=512m -v $D/$R/$1:/work rtl-shot-$V sleep infinity >/dev/null; }
run host 10.89.47.11; run ctl 10.89.47.20
cp shot16/xorg.sh shot16/host.sh shot16/pattern.py shot16/xwd2png.py shot16/imgcmp.py $R/host/
cp shot16/ctl.sh shot16/video.py shot16/imgcmp.py $R/ctl/
./p.sh exec --user root rtl-host bash /work/xorg.sh $W $H | tee -a $R/ctl/steps.log
./p.sh exec rtl-host /work/host.sh "XORG16-$V" | tee -a $R/ctl/steps.log
./p.sh exec rtl-ctl /work/ctl.sh setup
echo "variant $V ${W}x$H: image $(./p.sh image inspect rtl-shot-$V --format '{{.Id}}' | cut -c1-12), deb lib sha256 $(./p.sh run --rm rtl-shot-$V sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16)" | tee -a $R/ctl/steps.log
