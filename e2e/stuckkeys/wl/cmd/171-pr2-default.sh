set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
rd_procs
run_case default pr2
log_lines pr2-default
