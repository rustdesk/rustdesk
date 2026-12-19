set -x
source $HOME/w/src/e2e/i17719/common.sh
# Back to the SDDM greeter: no autologin, restart sddm.
vm 'rm -f /etc/sddm.conf.d/zz-e2e-autologin.conf; systemctl restart sddm'
sleep 40
vm_state
bash $E/case.sh 065-greeter
