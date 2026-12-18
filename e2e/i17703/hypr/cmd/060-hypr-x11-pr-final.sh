set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
# Final pr build (145) on Hyprland and X11 (openbox).
vm 'printf "[Autologin]\nUser=alice\nSession=hyprland\n" > /etc/sddm.conf.d/autologin.conf; systemctl reboot' || true
sleep 20; wait_ssh; sleep 40
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw; sha256sum /opt/rd-pr/usr/share/rustdesk/lib/libapp.so'
hy hyprctl version | head -1
set +x
for c in hyprland hyprland-suppress hyprland-float; do
  vmcp $F/files/$c.lua root@127.0.0.1:/tmp/
  vm "install -o alice -g alice -m 644 /tmp/$c.lua /home/alice/.config/hypr/hyprland.lua"
  hy hyprctl reload; sleep 2
  case $c in
    hyprland) main_test pr tiled3; sub_test pr tiled3 --file-transfer '10\.0\.2\.2'; for V in base pr; do sub_test $V tiled3 --connect '10\.0\.2\.2'; done;;
    hyprland-suppress) main_test pr suppress3;;
    hyprland-float) main_test pr float3;;
  esac
done
x11_test pr
