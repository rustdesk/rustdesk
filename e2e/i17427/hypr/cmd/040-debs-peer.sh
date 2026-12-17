set -x
source $HOME/w/src/e2e/i17427/hypr/lib.sh
cd $W
# Debs: master's Full Flutter CI (e1de17b6f) and the e2e build run (base / pr rebuilt the same way).
gh run download 49969209636 -R rustdesk/rustdesk -n rustdesk-1.5.5-x86_64.deb -D $W/deb-master-ci
gh run download 49977568134 -R rustdesk/rustdesk -n deb-base -D $W/deb-base
gh run download 49977568134 -R rustdesk/rustdesk -n deb-pr -D $W/deb-pr
for v in master-ci base pr; do
  d=$(ls $W/deb-$v/*.deb); mkdir -p $W/rd-$v && dpkg-deb -x $d $W/rd-$v
  sha256sum $W/rd-$v/usr/share/rustdesk/rustdesk $W/rd-$v/usr/share/rustdesk/lib/libapp.so
  tar -C $W/rd-$v -czf $W/rd-$v.tgz usr
  vmcp $W/rd-$v.tgz root@127.0.0.1:/root/
  vm "mkdir -p /opt/rd-$v && tar -C /opt/rd-$v -xzf /root/rd-$v.tgz"
done
vm 'ldd /opt/rd-pr/usr/share/rustdesk/lib/librustdesk.so /opt/rd-pr/usr/share/rustdesk/rustdesk | grep "not found" || echo "all libs found"'
# Throwaway password, never printed: kept out of $W/out.
head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16 > $W/rdpw
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
# Peer: master-ci build in a container on the runner host; the VM reaches it at 10.0.2.2:21118.
mkdir -p $W/peer-out $W/peer-secret
dpkg-deb -f $(ls $W/deb-master-ci/*.deb) Depends > $W/peer-out/depends.txt
cp $W/rdpw $W/peer-secret/pw
sudo rm -rf /opt/rd && sudo cp -a $W/rd-master-ci /opt/rd
docker run -d --name peer --network host -v /opt/rd:/opt/rd:ro -v $E:/e2e:ro \
  -v $W/peer-out:/e2e-out:ro -v $W/peer-secret:/e2e-secret:ro ubuntu:24.04 bash /e2e/peer.sh
for i in $(seq 1 240); do ss -ltn | grep -q ':21118 ' && break; sleep 1; done
ss -ltn | grep ':21118 ' || docker logs peer | tail -20
vm 'timeout 5 bash -c "</dev/tcp/10.0.2.2/21118" && echo "peer reachable from the VM"'
# Control window: a plain GTK window that never asks for an inhibitor.
hy "setsid -f bash -c 'echo \$\$ > /tmp/e2e/ctrl.pid; exec env GDK_BACKEND=wayland python3 /usr/local/bin/e2e-control.py' > /tmp/e2e/control.log 2>&1 < /dev/null"
sleep 4
hy hyprctl clients -j | jq -c '.[]|{class,title,pid}'
