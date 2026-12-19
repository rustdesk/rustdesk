set -x
source $HOME/w/src/e2e/i17719/common.sh
vm 'rm -f /etc/sddm.conf.d/zz-e2e-autologin.conf; systemctl restart sddm'
sleep 40
vm_state
bash $E/relink.sh 064; bash $E/case.sh 064-bochs-greeter
bash $E/relink.sh 065; bash $E/case.sh 065-bochs-greeter
