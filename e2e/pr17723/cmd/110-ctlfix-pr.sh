set -x
source $HOME/w/src/e2e/pr17723/common.sh
# The extracted controller aborted on a missing libEGL.so.1 in every earlier round.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq libegl1 libgl1 libgles2 libgl1-mesa-dri libegl-mesa0 x11-utils > $W/apt-egl.log 2>&1; echo apt=$?
for f in $W/ctl/usr/share/rustdesk/rustdesk $W/ctl/usr/share/rustdesk/lib/*.so; do ldd $f | grep "not found"; done
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq libdrm-tests > /tmp/apt-mt.log 2>&1; echo mt=$?; which modetest'
vmcp $E/uev.py root@127.0.0.1:/root/e2e/
vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16'
bash $E/replug.sh pr 3
