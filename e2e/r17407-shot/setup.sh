#!/bin/bash
# setup.sh: build the image from the master nightly .deb and start hosta/hostb/hostc/ctl (run on ovh-da1).
# Keep one ssh session open meanwhile (ssh ovh-da1 'sleep 21600'): the ubuntu user has no linger.
D=~/rd-r17407-shot; cd $D
mkdir -p img work/{hosta,hostb,hostc,ctl}
cp Containerfile loginctl zenity img/
curl -sSL -o img/rustdesk.deb https://github.com/rustdesk/rustdesk/releases/download/nightly/rustdesk-1.5.5-x86_64.deb
sha256sum img/rustdesk.deb   # 594c6435...a00e = run 50699406314 on 0d0ed8b3e (2026-12-21)
./p.sh build -t shot -f img/Containerfile img >img.log 2>&1
python3 -c "import secrets;print(secrets.token_urlsafe(12))" > work/pw.txt
for d in hosta hostb hostc ctl; do cp work/pw.txt work/$d/pw; done
./p.sh network create --subnet 10.89.17.0/24 shotnet
run() { ./p.sh run -d --name $1 --hostname $1 --network shotnet:ip=$2 --userns=keep-id --user 1000:1000 --shm-size=512m $3 \
  -v $D/work/$1:/work shot sleep infinity; }
run hosta 10.89.17.11; run hostb 10.89.17.12 "--cap-add NET_ADMIN"; run hostc 10.89.17.13; run ctl 10.89.17.20
cp host.sh work/hosta/; cp host2.sh work/hostb/; cp host.sh work/hostc/; cp ctl.sh work/ctl/
./p.sh exec hosta /work/host.sh "HOST A" red 700001711
./p.sh exec hostb /work/host2.sh 700001712
./p.sh exec -e DEPTH=16 hostc /work/host.sh "HOST C16" purple 700001713   # 16-bit X display (side check)
./p.sh exec ctl /work/ctl.sh setup
