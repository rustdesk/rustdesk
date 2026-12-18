source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/lock.sh
wait_log build.log && swap_lib master || exit 1
round master
vm "systemd-run --unit=rdrebuild -p Nice=10 /root/rebuild.sh fix"
