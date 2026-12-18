source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=x11
echo "### fix (d64a4d615) with the e2e gate"
race fix
