set -x
source $HOME/w/src/e2e/pr17723/common.sh
echo "RESULT passes-pr lib: $(vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16')"
bash $E/passes.sh passes-pr 2
