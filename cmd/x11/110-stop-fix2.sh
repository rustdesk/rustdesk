source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=x11
PR_UNIT=1
for how in stop pacman deb; do echo "### fix (b82968c5e), the PR unit: $how"; stopped fix2 $how; restore_rd $how lib-pr.so; done
