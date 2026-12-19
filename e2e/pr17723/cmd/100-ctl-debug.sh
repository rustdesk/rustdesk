set -x
source $HOME/w/src/e2e/pr17723/common.sh
cat $W/ctl.log | redact | tail -60
ldd $W/ctl/usr/share/rustdesk/rustdesk | grep "not found"
ldd $W/ctl/usr/share/rustdesk/lib/librustdesk.so | grep "not found"
ls $W/ctl/usr/share/rustdesk/ $W/ctl/usr/share/rustdesk/lib | head -30
pgrep -a Xvfb; pgrep -a openbox
DISPLAY=:1 xdpyinfo | head -5
HOME=$W/ctlhome DISPLAY=:1 timeout 25 $W/ctl/usr/share/rustdesk/rustdesk --connect 127.0.0.1 --password $RDPW 2>&1 | redact | tail -60
ls -R $W/ctlhome/.local/share/logs 2>/dev/null | head; tail -40 $W/ctlhome/.local/share/logs/RustDesk/*/*.log 2>/dev/null | redact
shot_ctl 100-debug
