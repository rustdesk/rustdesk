set -x
source $HOME/w/src/e2e/pr17723/common.sh
vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so'
bash $E/replug.sh base 3
