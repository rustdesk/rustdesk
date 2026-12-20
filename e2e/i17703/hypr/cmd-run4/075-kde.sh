source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
envcheck kd
kde_test pr main '^RustDesk$'
kde_test pr file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@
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
adj_test kde pr 1
true
