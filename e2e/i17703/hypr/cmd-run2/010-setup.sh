set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
mkdir -p $W/out/shots
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules
sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm
sudo apt-get update -q
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq qemu-system-x86 qemu-utils cloud-image-utils socat imagemagick > $W/apt-host.log 2>&1; echo apt=$?
curl -sfLo base.img https://geo.mirror.pkgbuild.com/images/v20261201.633489/Arch-Linux-x86_64-cloudimg-20261201.633489.qcow2
echo "5f4797b16fa8a3eb8a0fcb1bb14ba779e5f229122a23c605715ad43a4d57f361  base.img" | sha256sum -c || exit 1
qemu-img create -f qcow2 -F qcow2 -b base.img vm.qcow2 40G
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
qemu-system-x86_64 -enable-kvm -cpu host -smp 3 -m 8192 -device virtio-vga,xres=1600,yres=1000 -display none -device qemu-xhci -device usb-tablet \
  -drive file=vm.qcow2,if=virtio -drive file=seed.img,if=virtio,format=raw \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-pci,netdev=n0 \
  -monitor unix:$W/mon.sock,server,nowait -qmp unix:$W/qmp.sock,server,nowait -serial file:$W/out/serial.log -daemonize -pidfile $W/qemu.pid
wait_ssh && vm 'cloud-init status --wait; uname -a; df -h /; nproc; free -g'
