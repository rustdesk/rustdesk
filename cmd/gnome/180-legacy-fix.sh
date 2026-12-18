source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
echo "### fix with the e2e gate, SetCrtcGamma backend"
legacy_lib lp-fixgate.diff && race legacy-fix
