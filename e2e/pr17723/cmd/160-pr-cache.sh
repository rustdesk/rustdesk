set -x
source $HOME/w/src/e2e/pr17723/common.sh
vm 'sed -i "s/AutomaticLoginEnable=false/AutomaticLoginEnable=true/" /etc/gdm3/custom.conf; systemctl restart gdm3'
sleep 45
bash $E/replug2.sh pr-cache 0 3
