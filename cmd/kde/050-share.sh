source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=kde
vmcp $F/kde-share.py root@127.0.0.1:/usr/local/bin/; vm 'chmod 755 /usr/local/bin/kde-share.py'
echo "### answer the picker once (it remembers the choice); a fresh service so that a CM exit does not restart --server"
vm 'loginctl unlock-sessions'; mon "mouse_move 5 5" >/dev/null
vm 'systemctl restart rustdesk; sleep 12'
rc_start share
echo login >&3
for i in $(seq 1 10); do sleep 1; sess 'python3 /usr/local/bin/kde-share.py Virtual-2' 2>&1 | tee /tmp/ks.txt; grep -q "^press True" /tmp/ks.txt && break; done
sleep 8; shot kde-share-after
cat $RCL
echo shot base >&3; sleep 3
echo on >&3; sleep 3; screen share-on
echo off >&3; sleep 3
cat $RCL | tail -6
rc_end
