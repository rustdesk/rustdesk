set -x
source $HOME/w/src/lib/common.sh
cd $W
# rustdesk/rustdesk#17536's CI build (8e3589b79), unmodified.
RUN=49503664729
gh run download $RUN -R rustdesk/rustdesk -n rustdesk-1.5.5-x86_64.deb -D $W/debpr
sha256sum $W/debpr/*.deb
vmcp $W/debpr/rustdesk-1.5.5-x86_64.deb root@127.0.0.1:/root/rdpr.deb
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq /root/rdpr.deb > /tmp/apt-rd.log 2>&1; echo apt=$?; tail -2 /tmp/apt-rd.log; sleep 10; systemctl is-active rustdesk; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
dpkg-deb --fsys-tarfile $W/debpr/rustdesk-1.5.5-x86_64.deb | tar -xO ./usr/share/rustdesk/lib/librustdesk.so | sha256sum
vm "rustdesk --option custom-rendezvous-server $HOSTIP; rustdesk --option key '$(cat $W/srv/id_ed25519.pub)'; rustdesk --option allow-drm-capture Y"
vm 'systemctl restart rustdesk; sleep 20; systemctl is-active rustdesk'
# Only once the service answers: set right after the install, the password did not take.
vm "rustdesk --password $RDPW"; sleep 3
vm 'tail -2 /root/.local/share/logs/RustDesk/password/rustdesk_rCURRENT.log; grep -E "rendezvous|^key|drm" /root/.config/rustdesk/RustDesk2.toml | sed "s/^key = .*/key = <set>/"'
vm 'rustdesk --get-id' | tail -1 > $W/peerid; test -s $W/peerid && echo "peer id recorded"
sleep 10; grep -c . $W/srv/hbbs.log; tail -3 $W/srv/hbbs.log | cut -c1-120
