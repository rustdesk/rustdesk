set -x
source $HOME/w/src/e2e/i17719/common.sh
vmcp $W/deb/base/rustdesk-1.5.5-x86_64.deb root@127.0.0.1:/root/base.deb
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq /root/base.deb > /tmp/apt-rd.log 2>&1; echo apt=$?; tail -2 /tmp/apt-rd.log'
wait_listen
vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; rustdesk --option allow-drm-capture Y; rustdesk --option verification-method use-permanent-password; rustdesk --option approve-mode password"
sleep 2
vm 'systemctl restart rustdesk'
wait_listen
vm "rustdesk --password $RDPW; echo rc=\$?"
sleep 3
vm 'systemctl restart rustdesk'
wait_listen
vm 'grep -E "direct-server|drm|rendezvous|verification|approve" /root/.config/rustdesk/RustDesk2.toml; ls -l /usr/lib/rustdesk/; sha256sum /usr/lib/rustdesk/libdrmtap.so.0.*'
rd_procs
vm 'mkdir -p /root/e2e'
vmcp $E/poll.py $E/ld.py root@127.0.0.1:/root/e2e/
