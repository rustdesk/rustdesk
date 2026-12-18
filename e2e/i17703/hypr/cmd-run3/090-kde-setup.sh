source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
vm 'pacman -S --noconfirm --needed plasma-desktop > /tmp/pacman-kde.log 2>&1; echo pacman=$?; tail -2 /tmp/pacman-kde.log; pacman -Q kwin plasma-workspace'
# Idle screen-off and the lock screen ate every click in the first KDE run: both off.
vm 'printf "[Autologin]\nUser=alice\nSession=plasma\n" > /etc/sddm.conf.d/autologin.conf
sudo -u alice kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false
sudo -u alice kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume false
sudo -u alice kwriteconfig6 --file kscreenlockerrc --group Daemon --key Timeout 0
cat /home/alice/.config/kscreenlockerrc
systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
source $F/tests.sh
vm "$KD systemctl --user stop plasma-powerdevil.service; $KD sh -c 'echo WAYLAND_DISPLAY=\$WAYLAND_DISPLAY'"
vm 'loginctl unlock-sessions; loginctl list-sessions --no-legend'
mon "screendump $W/k.ppm"; sleep 1; convert $W/k.ppm $OUTD/shots/kde-start.png
