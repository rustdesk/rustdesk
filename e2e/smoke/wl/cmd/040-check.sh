set -x
source $HOME/w/src/e2e/smoke/wl/common.sh
vm_state
rd_procs
vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done'
shot 040-desktop
