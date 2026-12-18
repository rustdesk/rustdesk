source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=x11
echo '### PR head (d64a4d615), the nightly unit: systemctl stop'
stopped head stop; restore_rd stop lib-pr.so
echo '### PR head, the nightly unit: pacman -R'
stopped head pacman; restore_rd pacman lib-pr.so
