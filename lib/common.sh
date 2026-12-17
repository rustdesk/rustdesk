# Sourced by every cmd/<de>/*.sh. Throwaway credentials only: logs and this branch are public.
W=$HOME/w
F=$W/src/files
OSPW=e2epass1
SSHO="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -i $W/vmkey"
vm() { ssh $SSHO -p 2222 root@127.0.0.1 "$@" < /dev/null; }
vmcp() { scp $SSHO -P 2222 "$@"; }
mon() { echo "$*" | socat - UNIX-CONNECT:$W/mon.sock; }
wait_ssh() { for i in $(seq 1 120); do vm true 2>/dev/null && return 0; sleep 5; done; echo "ssh timeout"; return 1; }
# Run a command as alice in her systemd user manager (session env imported by the desktop).
sess() { vm "systemd-run -q -M alice@.host --user --pipe --wait -p StandardInput=null -- bash -c $(printf %q "$1")"; }
# Start a long-running command as alice in the background, output appended to /tmp/<unit>.log.
sess_bg() { local unit=$1; shift; vm "rm -f /tmp/$unit.log; systemd-run -q -M alice@.host --user --unit=$unit -p StandardOutput=append:/tmp/$unit.log -p StandardError=append:/tmp/$unit.log -- bash -c $(printf %q "$*")"; }
# Screenshot of what QEMU's virtio-vga scans out (the physical output of head 0).
shot() { mon "screendump /tmp/qshot.ppm" >/dev/null; sleep 1; convert /tmp/qshot.ppm -resize 50% "$W/out/$1.png" && echo "shot $1: mean=$(convert /tmp/qshot.ppm -colorspace gray -format '%[fx:mean]' info:)"; }

setup_host() {
  set -x
  echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules
  sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm
  sudo apt-get update -q
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq qemu-system-x86 qemu-utils cloud-image-utils socat imagemagick > $W/apt-host.log 2>&1; echo apt=$?
  cd $W
  curl -sfLo base.img https://geo.mirror.pkgbuild.com/images/v20261201.633489/Arch-Linux-x86_64-cloudimg-20261201.633489.qcow2
  echo "5f4797b16fa8a3eb8a0fcb1bb14ba779e5f229122a23c605715ad43a4d57f361  base.img" | sha256sum -c || return 1
  qemu-img create -f qcow2 -F qcow2 -b base.img vm.qcow2 60G
  ssh-keygen -q -t ed25519 -N '' -f vmkey
  cat > user-data <<UD
#cloud-config
disable_root: false
ssh_pwauth: false
growpart: {mode: auto, devices: ['/']}
users:
  - name: alice
    plain_text_passwd: $OSPW
    lock_passwd: false
    shell: /bin/bash
runcmd:
  - mkdir -p /root/.ssh
  - echo "$(cat vmkey.pub)" > /root/.ssh/authorized_keys
  - chmod 600 /root/.ssh/authorized_keys
UD
  cloud-localds seed.img user-data
  set +x
}

boot_vm() { # $1 = display device args
  cd $W
  qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 12288 $1 -display none \
    -drive file=vm.qcow2,if=virtio -drive file=seed.img,if=virtio,format=raw \
    -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-pci,netdev=n0 \
    -monitor unix:$W/mon.sock,server,nowait -serial file:$W/out/serial.log -daemonize -pidfile $W/qemu.pid
  wait_ssh && vm 'cloud-init status --wait; uname -r; nproc; free -g | head -2'
}

# Common guest setup: vkms, probe, tools. $1 = extra packages.
guest_base() {
  vm "pacman -Syu --noconfirm --needed $1 sddm libinput python python-evdev imagemagick > /tmp/pacman.log 2>&1; echo pacman=\$?; tail -3 /tmp/pacman.log"
  vm 'echo vkms > /etc/modules-load.d/vkms.conf; mkdir -p /etc/sddm.conf.d'
  vmcp $F/privacy-probe $F/vkms-crc $F/uinput-type $F/mutter-cast.py $F/evwatch.py $F/portal-cast.py $F/kde-picker.py root@127.0.0.1:/usr/local/bin/
  vm 'chmod 755 /usr/local/bin/privacy-probe /usr/local/bin/vkms-crc /usr/local/bin/uinput-type /usr/local/bin/*.py'
}

autologin_reboot() { # $1 = session name, $2 = extra sddm lines
  vm "printf '[Autologin]\nUser=alice\nSession=$1\n$2' > /etc/sddm.conf.d/autologin.conf; systemctl enable sddm; systemctl set-default graphical.target"
  vm 'systemctl reboot' || true
  sleep 20; wait_ssh; sleep 45
  vm 'loginctl list-sessions --no-legend; lsmod | grep -E "^(vkms|virtio_gpu)"; for c in /sys/class/drm/card?; do echo "$c $(basename $(readlink -f $c/device/driver))"; done'
  sess 'systemctl --user show-environment | grep -E "WAYLAND|DISPLAY|XDG_CURRENT|XAUTH"'
}

# Refresh the probe binary in the guest (after a rebuild).
update_probe() { vmcp $F/privacy-probe root@127.0.0.1:/usr/local/bin/ && vm 'chmod 755 /usr/local/bin/privacy-probe; md5sum /usr/local/bin/privacy-probe'; }
mean() { convert "$1" -colorspace gray -format '%[fx:mean]' info: 2>/dev/null; }
fetch() { vmcp root@127.0.0.1:$1 $W/out/$2 >/dev/null 2>&1 && echo "$2 mean=$(mean $W/out/$2)"; }

# Local input blocking: physical (QEMU PS/2) input must vanish, RustDesk's own uinput must pass.
grab_test() {
  vm 'systemctl stop evw grab 2>/dev/null; rm -f /tmp/ev.log /tmp/grab.log; systemd-run -q --unit=evw -p StandardOutput=append:/tmp/ev.log python3 -u /usr/local/bin/evwatch.py'
  sleep 3
  phys() { vm "grep '^EV' /tmp/ev.log | grep -vc \"'RustDesk UInput Keyboard'\\|'Some Other Keyboard'\""; }
  named() { vm "grep -c \"^EV '$1'\" /tmp/ev.log"; }
  mon sendkey a >/dev/null; mon mouse_move 15 15 >/dev/null; sleep 1; local p0=$(phys); echo "GRAB physical before grab: $p0 events (expect >0)"
  mon "sendkey shift 4000" >/dev/null; sleep 1
  vm 'systemd-run -q --unit=grab -p StandardOutput=append:/tmp/grab.log /usr/local/bin/privacy-probe grab --secs 25'; sleep 4
  local p1=$(phys)
  mon sendkey b >/dev/null; mon mouse_move 20 20 >/dev/null; sleep 1; local p2=$(phys); echo "GRAB physical while grabbed: $((p2-p1)) new (expect 0)"
  vm 'uinput-type "RustDesk UInput Keyboard" "zz"'; sleep 1; echo "GRAB own uinput while grabbed: $(named 'RustDesk UInput Keyboard') (expect 4)"
  vm 'uinput-type "Some Other Keyboard" "yy"'; sleep 1; echo "GRAB foreign uinput while grabbed: $(named 'Some Other Keyboard') (expect 0)"
  sleep 18; local p5=$(phys); mon sendkey c >/dev/null; mon mouse_move 10 10 >/dev/null; sleep 1; local p6=$(phys); echo "GRAB physical after release: $((p6-p5)) new (expect >0)"
  vm 'cat /tmp/grab.log; grep -E "^(ADD|DEL)" /tmp/ev.log; grep "^EV" /tmp/ev.log | cut -d" " -f2- | sort | uniq -c | sort -rn | head -20'
}
