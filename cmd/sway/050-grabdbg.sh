source $HOME/w/src/lib/common.sh
vm 'head -30 /tmp/libin.log; pacman -Ql libinput | grep bin/; ls /usr/lib/libinput/ | head; systemctl status libin --no-pager | tail -5'
vm 'rm -f /tmp/l2.log; systemd-run -q --unit=libin2 -p StandardOutput=append:/tmp/l2.log -p StandardError=append:/tmp/l2.log libinput debug-events'; sleep 3
mon sendkey a; mon mouse_move 30 30; sleep 2
vm 'head -30 /tmp/l2.log; systemctl stop libin2'
