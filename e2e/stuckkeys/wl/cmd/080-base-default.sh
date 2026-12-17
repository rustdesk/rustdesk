set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
rd_procs
run_case default base
log_lines base-default
