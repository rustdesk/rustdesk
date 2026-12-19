set -x
source $HOME/w/src/e2e/i17719/common.sh
# The same grabs, saved as images: each frame read as XRGB8888, which is all RustDesk accepts.
gcc -O2 -Wall -I$W/pin/third_party/libdrmtap/include $E/bx24probe.c -o $W/bx24probe -ldl && vmcp $W/bx24probe root@127.0.0.1:/root/e2e/
vm 'systemctl stop sddm rustdesk; sleep 3; modprobe vkms; ls /dev/dri'
dump() { # drv card fmt
  vm "conn=\$(modetest -M $1 -c | awk '/\\tconnected/ {print \$1; exit}'); (sleep 10) | modetest -M $1 -s \$conn:#0@$3 > /dev/null 2>&1 &
      sleep 4; for l in 0.6.4 0.6.5; do /root/e2e/bx24probe /usr/lib/rustdesk/libdrmtap.so.\$l $2 0 /root/e2e/$1-$3-\$l.ppm | cut -c1-60; done; sleep 8"
  for l in 0.6.4 0.6.5; do vmcp root@127.0.0.1:/root/e2e/$1-$3-$l.ppm $W/ && convert $W/$1-$3-$l.ppm $W/out/grab-$1-$3-$l.png; done
}
dump bochs-drm /dev/dri/card0 BX24
dump vkms /dev/dri/card1 BA24
vm 'systemctl start sddm rustdesk'
ls -l $W/out/grab-*.png
echo "RESULT dumps: $(ls $W/out/grab-*.png | wc -l) images"
