set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
vm 'pacman -S --noconfirm --needed plasma-desktop > /tmp/pacman-kde.log 2>&1; echo pacman=$?; tail -2 /tmp/pacman-kde.log; pacman -Q kwin plasma-workspace; ls /usr/share/wayland-sessions/'
vm 'printf "[Autologin]\nUser=alice\nSession=plasma\n" > /etc/sddm.conf.d/autologin.conf; systemctl reboot' || true
sleep 20; wait_ssh; sleep 60
vm 'loginctl list-sessions --no-legend; for s in $(loginctl list-sessions --no-legend | awk "{print \$1}"); do loginctl show-session $s -p Type -p Class -p Desktop -p State; done; ls -l /run/user/1000/ | grep wayland'
KD='sudo -u alice env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
vm "$KD setsid -f bash -c 'echo \$\$ > /tmp/e2e/rd.pid; exec env GDK_BACKEND=wayland /opt/rd-base/usr/share/rustdesk/rustdesk' > /tmp/e2e/kde-probe.log 2>&1 < /dev/null"
sleep 15
vm "$KD busctl --user --json=short call org.kde.KWin /WindowsRunner org.kde.krunner1 Match s RustDesk"; echo
id=$(vm "$KD busctl --user --json=short call org.kde.KWin /WindowsRunner org.kde.krunner1 Match s RustDesk" | jq -r '.data[0][0][0]' | sed 's/^[0-9]*_//')
echo "uuid=$id"
vm "$KD busctl --user --json=short call org.kde.KWin /KWin org.kde.KWin getWindowInfo s '$id'"; echo
mon "screendump $W/kde.ppm"; sleep 1; convert $W/kde.ppm $OUTD/shots/kde-probe.png
P=$(vm cat /tmp/e2e/rd.pid); vm "kill -TERM -- -$P; sleep 2; kill -KILL -- -$P 2>/dev/null; true"
