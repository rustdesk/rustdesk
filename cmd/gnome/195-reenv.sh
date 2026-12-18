source $HOME/w/src/lib/common.sh
DE=gnome
echo '### third pass: 0bc4581f1; the session after the reboot'
sess_bg kgx 'kgx -- watch -n 0.3 date'; sleep 3
bash $HOME/w/src/cmd/gnome/040-env.sh
