source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'journalctl -u rustdesk --no-pager --since "09:36:00" --until "09:37:20" | grep -vE "audit|Audit|register_pk|TCP proxy|Caused by|Connection refused|^\S+ \S+ \S+ \S+ rustdesk\[[0-9]+\]:\s*$|sysinfo"' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' | cut -c1-400 > $W/out/diag-flow.txt
wc -l $W/out/diag-flow.txt
