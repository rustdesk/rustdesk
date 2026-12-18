# Sourced by every cmd/<de>/*.sh. Throwaway credentials only: logs and this branch are public.
RDPW=E2e-Privacy-7731
BASE=dff642df15a7cbb21da025bd2c08879df464c8a9
NIGHTLY_RUN=50190213492
BUILD_DEPS="base-devel git rust clang cmake nasm gtk3 xdotool libxcb libxfixes libxtst alsa-lib libpulse gstreamer gst-plugins-base libva libvdpau pam libvpx libyuv opus aom libdrm openssl-3 libappindicator-gtk3 python-pillow"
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
    -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:21118-:21118 -device virtio-net-pci,netdev=n0 \
    -monitor unix:$W/mon.sock,server,nowait -serial file:$W/out/serial.log -daemonize -pidfile $W/qemu.pid
  wait_ssh && vm 'cloud-init status --wait; uname -r; nproc; free -g | head -2'
}

# Common guest setup: vkms, probe, tools. $1 = extra packages.
guest_base() {
  vm "pacman -Syu --noconfirm --needed $1 sddm libinput python python-evdev imagemagick $BUILD_DEPS > /tmp/pacman.log 2>&1; echo pacman=\$?; tail -3 /tmp/pacman.log"
  vm 'echo vkms > /etc/modules-load.d/vkms.conf; mkdir -p /etc/sddm.conf.d'
  vmcp $F/vkms-crc $F/vkms-crcrun $F/uinput-type $F/evwatch.py $F/kde-picker.py $F/lockwatch.py root@127.0.0.1:/usr/local/bin/
  vm 'chmod 755 /usr/local/bin/vkms-crc /usr/local/bin/vkms-crcrun /usr/local/bin/uinput-type /usr/local/bin/*.py'
}

autologin_reboot() { # $1 = session name, $2 = extra sddm lines
  vm "printf '[Autologin]\nUser=alice\nSession=$1\n$2' > /etc/sddm.conf.d/autologin.conf; systemctl enable sddm; systemctl set-default graphical.target"
  vm 'systemctl reboot' || true
  sleep 20; wait_ssh; sleep 45
  vm 'loginctl list-sessions --no-legend; lsmod | grep -E "^(vkms|virtio_gpu)"; for c in /sys/class/drm/card?; do echo "$c $(basename $(readlink -f $c/device/driver))"; done'
  sess 'systemctl --user show-environment | grep -E "WAYLAND|DISPLAY|XDG_CURRENT|XAUTH"'
}

mean() { convert "$1" -colorspace gray -format '%[fx:mean]' info: 2>/dev/null; }
fetch() { vmcp root@127.0.0.1:$1 $W/out/$2 >/dev/null 2>&1 && echo "$2 mean=$(mean $W/out/$2)"; }


# Runner side: the nightly Arch package, its run's bridge files and the controller's protobuf code.
host_rd() {
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq python3-protobuf protobuf-compiler python3-av python3-pil > $W/apt-rd.log 2>&1; echo apt-rd=$?
  mkdir -p $W/pb && protoc --python_out=$W/pb -I $F $F/message.proto && cp $F/rdctl.py $W/pb/
  gh release download nightly -R rustdesk/rustdesk -p 'rustdesk-1.5.5-0-x86_64.pkg.tar.zst' -D $W/nightly --clobber
  gh run download $NIGHTLY_RUN -R rustdesk/rustdesk -n bridge-artifact-flutter-3.44 -D $W/bridge
  sha256sum $W/nightly/*; find $W/bridge -type f
}

# Guest: install the nightly, configure direct access, start building librustdesk.so with the PR patch.
vm_rd() {
  vmcp $W/nightly/rustdesk-1.5.5-0-x86_64.pkg.tar.zst root@127.0.0.1:/root/nightly.pkg.tar.zst
  vm 'pacman -U --noconfirm /root/nightly.pkg.tar.zst > /tmp/pacman-rd.log 2>&1; echo pacman=$?; tail -2 /tmp/pacman-rd.log; sleep 5; systemctl is-active rustdesk'
  vm 'mkdir -p /root/bridge'
  vmcp $(find $W/bridge -name 'bridge_generated.rs' | head -1) $(find $W/bridge -name 'bridge_generated.io.rs' | head -1) root@127.0.0.1:/root/bridge/
  vmcp $F/build.sh root@127.0.0.1:/root/; vmcp $F/${LP:-lp.diff} root@127.0.0.1:/root/lp.diff
  vm "chmod +x /root/build.sh; systemd-run --unit=rdbuild -p Nice=10 /root/build.sh $BASE; sleep 5; tail -3 /root/build.log"
}

wait_build() {
  for i in $(seq 1 300); do vm 'grep -qE "BUILD-DONE|FAILED" /root/build.log' && break; sleep 10; done
  vm 'grep -E "^(Mon|Tue|Wed|Thu|Fri|Sat|Sun) |FAILED|BUILD-DONE|Finished|^error|^warning: unused|[0-9a-f]{64} " /root/build.log | tail -20'
  vm 'grep -q BUILD-DONE /root/build.log'
}

# Swap in the PR library, set the options (after the service is up, see the DRM VM notes).
vm_rd_pr() {
  vm "systemctl stop rustdesk; sleep 2; cp /root/lib-pr.so /usr/share/rustdesk/lib/librustdesk.so && sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 8"
  vm "rustdesk --option custom-rendezvous-server 127.0.0.1; rustdesk --option direct-server Y; ${1:+rustdesk --option allow-drm-capture $1;} rustdesk --password $RDPW"
  sleep 3
  vm 'systemctl restart rustdesk; sleep 12; systemctl is-active rustdesk; pgrep -a -f "[r]ustdesk --"; ss -ltnp | grep -c 21118; ls /tmp/RustDesk-service/'
}

# Later rounds: patch $1 (files/, default lp.diff), built incrementally in the first round's tree.
rebuild_pr() {
  vmcp $F/rebuild.sh root@127.0.0.1:/root/; vmcp $F/${1:-lp.diff} root@127.0.0.1:/root/lp.diff
  vm "chmod +x /root/rebuild.sh; rm -f /root/rebuild.log; systemd-run --unit=rdrebuild -p Nice=10 /root/rebuild.sh"
  for i in $(seq 1 300); do vm 'grep -qE "BUILD-DONE|FAILED" /root/rebuild.log' && break; sleep 10; done
  vm 'grep -E "^(Mon|Tue|Wed|Thu|Fri|Sat|Sun) |FAILED|BUILD-DONE|Finished|^error|[0-9a-f]{64} " /root/rebuild.log | tail -20'
  vm 'grep -q BUILD-DONE /root/rebuild.log'
}

# Headless outputs left by an earlier hotplug scenario: privacy mode refuses outputs without gamma.
unplug_headless() {
  case $DE in
    sway) sess 'for o in $(swaymsg -t get_outputs | grep -o "\"HEADLESS-[0-9]*\"" | tr -d "\""); do swaymsg output $o unplug; done; swaymsg -t get_outputs | grep -E "\"name\""' ;;
    hyprland) sess 'for o in $(hyprctl monitors | grep -o "HEADLESS-[0-9]*"); do hyprctl output remove $o; done; hyprctl monitors | grep -E "^Monitor"' ;;
  esac
}

rdlogs() { # Privacy mode lines from the service and the user server
  vm "grep -h -E \"${1:-Privacy mode|privacy|uinput control|Locking|lock}\" /root/.local/share/logs/RustDesk/service/*.log /home/alice/.local/share/logs/RustDesk/server/*.log /root/.local/share/logs/RustDesk/server/*.log 2>/dev/null | grep -v -i 'privacy_mode_impl\\|DEBUG' | tail -${2:-25}"
}

# GNOME: the SetCrtcGamma backend (Mutter 42-48), forced on this Mutter by building patch $1 without
# the calibration literal; installed as the running library.
legacy_lib() {
  vmcp $F/rebuild-legacy.sh root@127.0.0.1:/root/; vmcp $F/$1 root@127.0.0.1:/root/lp.diff
  vm "chmod +x /root/rebuild-legacy.sh; rm -f /root/rebuild-legacy.log; systemd-run --unit=rdrebuildlegacy-$RANDOM -p Nice=10 /root/rebuild-legacy.sh"
  for i in $(seq 1 300); do vm 'grep -qE "LEGACY-BUILD-DONE|FAILED" /root/rebuild-legacy.log' && break; sleep 10; done
  vm 'grep -E "E2eNoCalibrateMonitor|FAILED|LEGACY-BUILD-DONE|Finished|^error|[0-9a-f]{64} " /root/rebuild-legacy.log | tail -8'
  vm 'grep -q LEGACY-BUILD-DONE /root/rebuild-legacy.log' || return 1
  vm "systemctl stop rustdesk; sleep 2; cp /root/lib-legacy.so /usr/share/rustdesk/lib/librustdesk.so && sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 12; pgrep -a -f '[r]ustdesk --server'"
}
