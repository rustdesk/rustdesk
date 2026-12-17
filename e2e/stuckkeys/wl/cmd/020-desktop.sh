set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
vm 'export DEBIAN_FRONTEND=noninteractive; apt-get update -q >/dev/null; apt-get install -yq ubuntu-desktop-minimal libinput-tools python3-protobuf protobuf-compiler > /tmp/apt.log 2>&1; echo apt=$?; tail -3 /tmp/apt.log; systemctl set-default graphical.target; dpkg -l gnome-shell gdm3 mutter python3-protobuf | tail -4'
vm 'mkdir -p /etc/gdm3; printf "[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=alice\n" > /etc/gdm3/custom.conf; cat /etc/gdm3/custom.conf'
vm 'systemctl reboot' || true
sleep 20; wait_ssh
sleep 50
vm_state
shot 020-after-boot
