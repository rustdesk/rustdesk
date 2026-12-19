set -x
source $HOME/w/src/e2e/pr17723/common.sh
vm 'dpkg -i /root/base.deb > /tmp/dpkg-base.log 2>&1; echo rc=$?; tail -2 /tmp/dpkg-base.log'
wait_listen
echo "RESULT base lib: $(vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16')"
bash $E/replug.sh base 3
