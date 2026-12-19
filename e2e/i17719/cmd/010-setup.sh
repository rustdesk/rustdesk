set -x
source $HOME/w/src/e2e/i17719/common.sh
cd $W
# base = nightly of e52d5a3c7 (run 50416197451), libdrmtap 0.6.4 as shipped.
mkdir -p $W/deb/base
gh release download nightly -R rustdesk/rustdesk -p 'rustdesk-1.5.5-x86_64.deb' -D $W/deb/base
echo "ef8c9e4a1b3f993f1e3c5fee6249fb4c60eedae3b080d31e1acca2459e157ac8  $W/deb/base/rustdesk-1.5.5-x86_64.deb" | sha256sum -c && echo "RESULT deb: base sha256 verified" || { echo "RESULT deb: sha256 mismatch"; exit 1; }
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules
sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm
sudo apt-get update -q
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq qemu-system-x86 qemu-utils cloud-image-utils socat imagemagick xvfb openbox > $W/apt-host.log 2>&1; echo apt=$?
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
# QEMU std VGA = bochs-drm in the guest: a KMS card with no render node.
cat > $W/startvm.sh <<EOT
qemu-system-x86_64 -enable-kvm -cpu host -smp 3 -m 8192 -vga std -display none \
  -drive file=$W/vm.qcow2,if=virtio -drive file=$W/seed.img,if=virtio,format=raw \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:21118-:21118 -device virtio-net-pci,netdev=n0 \
  -monitor unix:$W/mon.sock,server,nowait -serial file:$W/serial.log -daemonize -pidfile $W/qemu.pid
EOT
bash $W/startvm.sh
wait_ssh && vm 'cloud-init status --wait; uname -r; head -3 /etc/os-release'
