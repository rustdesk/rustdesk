set -x
source $HOME/w/src/e2e/pr17723/common.sh
vmcp $E/hp.py root@127.0.0.1:/root/e2e/
echo "RESULT base-cache lib: $(vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16')"
bash $E/replug2.sh base-cache 0 3
