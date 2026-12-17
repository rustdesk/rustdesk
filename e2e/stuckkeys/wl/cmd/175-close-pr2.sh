set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vmcp $SRC/e2e/stuckkeys/case.py root@127.0.0.1:/root/e2e/
rd_procs
run_case close pr2
sleep 5
rd_procs
vm 'journalctl -u rustdesk --no-pager --since "-3min" | grep -E "panicked|runtime|Receive close|fix_key_down_timeout_at_exit|Connection closed|uinput" | grep -vE "audit|register_pk" | tail -30' | sed -E "s/\b[0-9]{9,10}\b/<id>/g" | cut -c1-300 > $W/out/journal-close-pr2.txt
cat $W/out/journal-close-pr2.txt
