source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Hyprland, the pr build only (base is byte-identical to runs 1-3).
vm 'sha256sum /opt/rd-base/usr/share/rustdesk/lib/libapp.so /opt/rd-pr/usr/share/rustdesk/lib/libapp.so'
envcheck hy
for c in hyprland hyprland-suppress hyprland-float; do
  vmcp $F/files/$c.lua root@127.0.0.1:/tmp/
  vm "install -o alice -g alice -m 644 /tmp/$c.lua /home/alice/.config/hypr/hyprland.lua"
  hy hyprctl reload; sleep 2
  case $c in
    hyprland) main_test pr tiled4; sub_test pr tiled4 --file-transfer '10\.0\.2\.2'; sub_test pr tiled4 --connect '10\.0\.2\.2';;
    hyprland-suppress) main_test pr suppress4;;
    hyprland-float) main_test pr float4;;
  esac
done
vm "install -o alice -g alice -m 644 /tmp/hyprland.lua /home/alice/.config/hypr/hyprland.lua"; hy hyprctl reload; sleep 2
adj_test hypr pr 0
true
