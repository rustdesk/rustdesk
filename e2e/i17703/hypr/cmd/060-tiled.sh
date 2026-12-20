source $HOME/w/src/e2e/i17703/hypr/lib.sh
rm -rf $W/secret
source $F/edge.sh
cd $W
# Default tiled layout, with a second tiled window (foot) so a tiled resize moves the split.
vmcp $F/files/hyprland.lua root@127.0.0.1:/tmp/
vm "install -o alice -g alice -m 644 /tmp/hyprland.lua /home/alice/.config/hypr/hyprland.lua"
hy hyprctl reload; sleep 2
hy "setsid -f foot > /tmp/e2e/foot.log 2>&1 < /dev/null"; sleep 3
for v in base pr; do edge_test $v; hy hyprctl clients -j | jq -c '.[]|{class,at,size,floating,fullscreen}'; done
seal edge-060
true
