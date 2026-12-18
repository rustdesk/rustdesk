source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/lock.sh
wait_log rebuild.log && swap_lib fix || exit 1
round fix
