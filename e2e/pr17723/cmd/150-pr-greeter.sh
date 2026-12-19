set -x
source $HOME/w/src/e2e/pr17723/common.sh
vm 'dpkg -i /root/pr.deb > /tmp/dpkg-pr.log 2>&1; echo rc=$?; tail -1 /tmp/dpkg-pr.log'
wait_listen
echo "RESULT pr-greeter lib: $(vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16')"
bash $E/replug2.sh pr-greeter 1 3
