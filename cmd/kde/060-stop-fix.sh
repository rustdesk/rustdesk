source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=kde
source $HOME/w/src/lib/kde.sh
PR_UNIT=1
echo '### fix (7653e1f4f), the PR unit: systemctl stop'
stopped fix stop
[ "$DE" = kde ] && echo "script loaded after stop: $(sess 'qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.isScriptLoaded rustdesk-privacy' 2>&1)"
restore_rd stop lib-pr.so
