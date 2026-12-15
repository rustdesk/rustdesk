set -x
source $HOME/w/src/lib/common.sh
vm 'export DEBIAN_FRONTEND=noninteractive; apt-get update -q >/dev/null; apt-get install -yq ubuntu-desktop-minimal libinput-tools > /tmp/apt.log 2>&1; echo apt=$?; tail -3 /tmp/apt.log; systemctl set-default graphical.target; dpkg -l gnome-shell gdm3 mutter | tail -3'
vm 'systemctl reboot' || true
sleep 20; wait_ssh
sleep 40
vm_state
shot 020-after-boot
