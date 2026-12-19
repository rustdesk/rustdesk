set -x
source $HOME/w/src/e2e/pr17723/common.sh
vm 'sed -i "s/AutomaticLoginEnable=true/AutomaticLoginEnable=false/" /etc/gdm3/custom.conf; systemctl restart gdm3'
sleep 30
bash $E/replug2.sh base-greeter 1 3
