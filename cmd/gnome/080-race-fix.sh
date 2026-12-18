source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
echo "### fix (d64a4d615) with the e2e gate, calibration backend"
race fix
