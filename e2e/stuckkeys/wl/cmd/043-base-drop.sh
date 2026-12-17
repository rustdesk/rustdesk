set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vmcp $SRC/e2e/stuckkeys/case.py root@127.0.0.1:/root/e2e/
rd_procs
run_case drop base
log_lines base-drop
