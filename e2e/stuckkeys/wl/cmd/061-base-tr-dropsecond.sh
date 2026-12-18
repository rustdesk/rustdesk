set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
rd_procs
run_case dropsecond base-tr "E2E_MODE=translate"
vm 'journalctl -u rustdesk --no-pager --since "-10min" | grep -E "Receive close|panicked|uinput|Connection (opened|closed)|Change permission|Fixed" | grep -vE "audit|register_pk" | tail -30' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' | cut -c1-300 > $W/out/journal-base-tr-dropsecond.txt
cat $W/out/journal-base-tr-dropsecond.txt
