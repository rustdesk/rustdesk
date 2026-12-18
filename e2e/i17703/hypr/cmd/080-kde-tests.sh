source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/kde2-start.png
set +x
for V in base pr; do kde_test $V main '^RustDesk$'; done
for V in base pr; do kde_test $V file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@; done
mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/kde2-end.png
# A KWin rule that maximizes RustDesk initially, with and without a saved restored frame.
vm "cat > /home/alice/.config/kwinrulesrc <<'R'
[General]
count=1
rules=e2e

[e2e]
Description=e2e maximize RustDesk initially
maximizehoriz=true
maximizehorizrule=3
maximizevert=true
maximizevertrule=3
wmclass=rustdesk
wmclassmatch=1
R
chown alice:alice /home/alice/.config/kwinrulesrc"
vm "$KD busctl --user call org.kde.KWin /KWin org.kde.KWin reconfigure"; sleep 2
for V in base pr; do kde_rule_test $V; done
vm "rm -f /home/alice/.config/kwinrulesrc"; vm "$KD busctl --user call org.kde.KWin /KWin org.kde.KWin reconfigure"
mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/kde2-final.png
