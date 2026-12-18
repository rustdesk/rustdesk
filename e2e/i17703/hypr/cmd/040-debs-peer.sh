set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# Debs: master's Full Flutter CI (15624fb6f) for the peer; base (15624fb6f) and pr (96b0d9a63, Hyprland-only) from build run 50319135315.
R=50319135315
for i in $(seq 1 60); do [ "$(gh run view $R -R rustdesk/rustdesk --json status --jq .status)" = completed ] && break; sleep 30; done
gh run view $R -R rustdesk/rustdesk --json conclusion,headSha
gh run download 50218663096 -R rustdesk/rustdesk -n rustdesk-1.5.5-x86_64.deb -D $W/deb-master-ci
for v in base pr; do gh run download $R -R rustdesk/rustdesk -n deb-$v -D $W/deb-$v; cat $W/deb-$v/head.txt $W/deb-$v/blobs.txt; done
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
vmcp $F/files/e2e-launch root@127.0.0.1:/usr/local/bin/; vm chmod 755 /usr/local/bin/e2e-launch
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
# Peer: master-ci build in a container on the runner host; the VM reaches it at 10.0.2.2:21118.
mkdir -p $W/peer-out $W/peer-secret
dpkg-deb -f $(ls $W/deb-master-ci/*.deb) Depends > $W/peer-out/depends.txt
cp $W/rdpw $W/peer-secret/pw
sudo rm -rf /opt/rd && sudo cp -a $W/rd-master-ci /opt/rd
docker run -d --name peer --network host -e PEER_RES=1024x640 -v /opt/rd:/opt/rd:ro -v $E:/e2e:ro \
  -v $W/peer-out:/e2e-out:ro -v $W/peer-secret:/e2e-secret:ro ubuntu:24.04 bash /e2e/peer.sh
for i in $(seq 1 240); do ss -ltn | grep -q ':21118 ' && break; sleep 1; done
ss -ltn | grep ':21118 ' || docker logs peer | tail -20
vm 'timeout 5 bash -c "</dev/tcp/10.0.2.2/21118" && echo "peer reachable from the VM"'
# A second tiled window on the workspace, so Hyprland's own maximize mode is visible.
hy "setsid -f foot > /tmp/e2e/foot.log 2>&1 < /dev/null"
sleep 3
hy hyprctl clients -j | jq -c '.[]|{class,title,pid,at,size,floating,fullscreen}'
