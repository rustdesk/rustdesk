source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
echo "### PR head with the e2e gate, SetCrtcGamma backend"
legacy_lib lp-headgate.diff && race legacy-head
