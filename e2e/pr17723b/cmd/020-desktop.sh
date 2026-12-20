set -x
source $HOME/w/src/e2e/pr17723b/common.sh
vm 'export DEBIAN_FRONTEND=noninteractive; apt-get update -q >/dev/null; apt-get install -yq ubuntu-desktop-minimal > /tmp/apt.log 2>&1; echo apt=$?; tail -3 /tmp/apt.log; systemctl set-default graphical.target; dpkg -l gnome-shell gdm3 mutter | tail -3'
vm 'mkdir -p /etc/gdm3; printf "[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=alice\n" > /etc/gdm3/custom.conf'
# No screen blanking or lock during the test.
vm 'mkdir -p /etc/dconf/db/local.d /etc/dconf/profile; printf "user-db:user\nsystem-db:local\n" > /etc/dconf/profile/user; printf "[org/gnome/desktop/session]\nidle-delay=uint32 0\n[org/gnome/desktop/screensaver]\nlock-enabled=false\n[org/gnome/settings-daemon/plugins/power]\nsleep-inactive-ac-type=\x27nothing\x27\n" > /etc/dconf/db/local.d/00-e2e; dconf update'
vm 'systemctl reboot' || true
sleep 20; wait_ssh
sleep 50
vm_state
heads
shot_vm 020-after-boot
