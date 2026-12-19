set -x
source $HOME/w/src/e2e/i17719/common.sh
# KWin picks XR24 on this bochs VM in every mode tried, so put a BGRX8888 (BX24) framebuffer on the
# bochs CRTC with modetest (sddm stopped, so modetest is the DRM master) and grab it through each
# libdrmtap build the way RustDesk does (drmtap_grab_mapped). Control: the same with XR24.
gcc -O2 -Wall -I$W/pin/third_party/libdrmtap/include $E/bx24probe.c -o $W/bx24probe -ldl && vmcp $W/bx24probe root@127.0.0.1:/root/e2e/
vm 'systemctl stop sddm rustdesk; sleep 3; ls /dev/dri; modetest -D /dev/dri/card0 -c | grep -E "^[0-9]+" | head -3'
for fmt in XR24 BX24; do
  vm "conn=\$(modetest -D /dev/dri/card0 -c | awk '/connected/ && !/disconnected/ {print \$1; exit}'); (sleep 20) | modetest -D /dev/dri/card0 -s \$conn:#0@$fmt > /tmp/mt-$fmt.log 2>&1 &
      sleep 4; grep -E 'format=|crtc\\[' /sys/kernel/debug/dri/0/state | head -4
      for l in 0.6.4 0.6.5; do /root/e2e/bx24probe /usr/lib/rustdesk/libdrmtap.so.\$l /dev/dri/card0 0 | sed \"s/^/RESULT scanout $fmt lib \$l: /\"; done
      sleep 18; head -5 /tmp/mt-$fmt.log" | tee $W/out/bx24-$fmt.txt
  grep '^RESULT' $W/out/bx24-$fmt.txt
done
vm 'modprobe vkms 2>&1; ls /dev/dri'
vm 'systemctl start sddm rustdesk'
