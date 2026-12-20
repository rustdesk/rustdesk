set -x
source $HOME/w/src/e2e/smoke/wl/common.sh
rd_procs
for c in default second drop dropsecond dropidle; do run_case $c wl ""; sleep 5; done
run_case dropsecond wl-tr "E2E_MODE=translate"
log_lines wl
vm 'journalctl -u rustdesk --no-pager --since "-40min" | grep -E "Receive close|panicked|uinput|Connection (opened|closed)|Change permission|Fixed" | grep -vE "audit|register_pk" | tail -60' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' | cut -c1-300 > $W/out/journal-wl.txt
vm 'cat /sys/class/input/event*/device/name'
