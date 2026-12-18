source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=kde
source $HOME/w/src/lib/kde.sh
echo "### fix (d64a4d615) with the e2e gate"
race fix
