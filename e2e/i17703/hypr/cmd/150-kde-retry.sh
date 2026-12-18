set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
# 130 ran into KDE's idle screen-off and lock screen: turn both off before the session starts.
vm 'printf "[Autologin]\nUser=alice\nSession=plasma\n" > /etc/sddm.conf.d/autologin.conf
for f in kscreenlockerrc powerdevilrc; do rm -f /home/alice/.config/$f; done
sudo -u alice kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false
sudo -u alice kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume false
sudo -u alice kwriteconfig6 --file kscreenlockerrc --group Daemon --key Timeout 0
cat /home/alice/.config/kscreenlockerrc
systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
vm "$KD systemctl --user stop plasma-powerdevil.service; $KD systemctl --user status plasma-powerdevil.service | head -3"
vm 'loginctl unlock-sessions; install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/kde2-start.png
set +x
for V in base pr; do kde_test $V main '^RustDesk$'; done
for V in base pr; do kde_test $V file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@; done
mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/kde2-end.png
