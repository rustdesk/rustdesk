#!/bin/bash
# setup.sh <m|f>: (re)start fixshot-{hosta,hostb,hostc,ctl} from image fixshot-<variant> with a fresh work dir
# (work -> work-<variant>-<time>), a new random password, then start the hosts and the controller's X session.
# Keep one ssh session open meanwhile (ssh ovh-da1 'sleep 21600'): the ubuntu user has no linger.
V=$1; D=~/fixshot-e2e; cd $D
for n in hosta hostb hostc ctl; do ./p.sh rm -f -t 0 fixshot-$n >/dev/null 2>&1; done
R=work-$V-$(date -u +%H%M%S); mkdir -p $R/{hosta,hostb,hostc,ctl}; ln -sfn $R work
python3 -c "import secrets;print(secrets.token_urlsafe(12))" > $R/pw.txt
for d in hosta hostb hostc ctl; do cp $R/pw.txt $R/$d/pw; done
./p.sh network exists fixshot-net || ./p.sh network create --subnet 10.89.27.0/24 fixshot-net >/dev/null
run() { ./p.sh run -d --name fixshot-$1 --hostname $1 --network fixshot-net:ip=$2 --userns=keep-id --user 1000:1000 \
  --shm-size=512m $3 -v $D/$R/$1:/work fixshot-$V sleep infinity >/dev/null; }
run hosta 10.89.27.11; run hostb 10.89.27.12 "--cap-add NET_ADMIN"; run hostc 10.89.27.13; run ctl 10.89.27.20
cp host.sh $R/hosta/; cp host2.sh $R/hostb/; cp host.sh $R/hostc/; cp ctl.sh $R/ctl/
./p.sh exec fixshot-hosta /work/host.sh "HOST A" red 700002711
./p.sh exec fixshot-hostb /work/host2.sh 700002712
./p.sh exec -e DEPTH=16 fixshot-hostc /work/host.sh "HOST C16" purple 700002713
./p.sh exec fixshot-ctl /work/ctl.sh setup
echo "variant $V: image $(./p.sh image inspect fixshot-$V --format '{{.Id}}' | cut -c1-12), lib sha256 $(./p.sh run --rm fixshot-$V sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16)" | tee -a $R/ctl/steps.log
