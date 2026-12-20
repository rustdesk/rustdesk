set -x
source $HOME/w/src/e2e/pr17723b/common.sh
cd $W
# base.deb only provides the package (service, Flutter UI, libdrmtap 0.6.4); its librustdesk.so is
# replaced by the two libraries built by e2e-pr17723b-build.yml. The controller is extracted from it.
mkdir -p $W/deb/base
gh release download nightly -R rustdesk/rustdesk -p 'rustdesk-1.5.5-x86_64.deb' -D $W/deb/base
echo "514bd249cb26c503fef25be4f56905f016942a4b66be3cd3519ced78085bd5ee  $W/deb/base/rustdesk-1.5.5-x86_64.deb" | sha256sum -c && echo "RESULT deb: nightly sha256 verified" || { echo "RESULT deb: sha256 mismatch"; exit 1; }
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules
sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm
sudo apt-get update -q
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq qemu-system-x86 qemu-utils cloud-image-utils socat imagemagick xvfb openbox > $W/apt-host.log 2>&1; echo apt=$?
qemu-system-x86_64 --version | head -1
curl -sfLo base.img https://cloud-images.ubuntu.com/releases/resolute/release-20261129/ubuntu-26.04-server-cloudimg-amd64.img
echo "28e6cfe70a195c262710462f8047639f7948b48adcb4a3f1417fe1a53850ab6d  base.img" | sha256sum -c || exit 1
qemu-img create -f qcow2 -F qcow2 -b base.img vm.qcow2 40G
ssh-keygen -q -t ed25519 -N '' -f vmkey
cat > user-data <<EOT
#cloud-config
disable_root: false
ssh_pwauth: false
users:
  - name: alice
    plain_text_passwd: $OSPW
    lock_passwd: false
    shell: /bin/bash
    groups: [sudo]
runcmd:
  - mkdir -p /root/.ssh
  - echo "$(cat vmkey.pub)" > /root/.ssh/authorized_keys
  - chmod 600 /root/.ssh/authorized_keys
EOT
cloud-localds seed.img user-data
# Two virtio-gpu heads: head 0 is on from boot, head 1 is driven by the VNC server below and is
# connected/disconnected through SetDesktopSize (vncsize.py), the same path a real replug takes
# (virtio-gpu display event -> kernel hotplug uevent -> compositor modeset).
qemu-system-x86_64 -enable-kvm -cpu host -smp 3 -m 8192 \
  -device virtio-vga,id=vga0,max_outputs=2,xres=1920,yres=1080 -display none \
  -vnc 127.0.0.1:1,display=vga0,head=1 \
  -drive file=vm.qcow2,if=virtio -drive file=seed.img,if=virtio,format=raw \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:21118-:21118 -device virtio-net-pci,netdev=n0 \
  -monitor unix:$W/mon.sock,server,nowait -serial file:$W/serial.log -daemonize -pidfile $W/qemu.pid
wait_ssh && vm 'cloud-init status --wait; uname -r; head -3 /etc/os-release'
nproc; free -g
