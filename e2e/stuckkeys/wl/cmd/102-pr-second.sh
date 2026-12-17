set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
rd_procs
run_case second pr
log_lines pr-second
