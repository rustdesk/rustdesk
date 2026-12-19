set -x
source $HOME/w/src/e2e/pr17723/common.sh
cd $W
# The two debs first: the PR artifact expires 2026-12-19 19:20 UTC, the nightly asset is replaced
# by the next nightly. base = nightly of e52d5a3c7 (the PR's merge base, run 50416197451);
# pr = Full Flutter CI 50370298421 of 9e00b8b23 (PR head).
mkdir -p $W/deb/base $W/deb/pr
gh release download nightly -R rustdesk/rustdesk -p 'rustdesk-1.5.5-x86_64.deb' -D $W/deb/base
gh api repos/rustdesk/rustdesk/actions/artifacts/17262167523/zip > $W/deb/pr.zip && unzip -o -q -d $W/deb/pr $W/deb/pr.zip
cat > $W/deb/SHA256SUMS <<EOT
ef8c9e4a1b3f993f1e3c5fee6249fb4c60eedae3b080d31e1acca2459e157ac8  $W/deb/base/rustdesk-1.5.5-x86_64.deb
a2887323cb8760aa5a929178d3dbd4de2fd41b77065811bdefb1206cf3f2ef75  $W/deb/pr/rustdesk-1.5.5-x86_64.deb
EOT
sha256sum -c $W/deb/SHA256SUMS && echo "RESULT debs: base and pr sha256 verified" || { echo "RESULT debs: sha256 mismatch"; exit 1; }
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
