set -x
source $HOME/w/src/e2e/i17719/common.sh
vm_state
bash $E/case.sh base-greeter
