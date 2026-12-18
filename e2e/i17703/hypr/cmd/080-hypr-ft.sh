source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
vmcp $F/files/hyprland.lua root@127.0.0.1:/tmp/
vm 'install -o alice -g alice -m 644 /tmp/hyprland.lua /home/alice/.config/hypr/hyprland.lua'
hy hyprctl reload; sleep 2
for V in base pr-full; do sub_test $V tiled --file-transfer '10\.0\.2\.2'; done
docker exec peer sh -c 'tail -5 /tmp/peer-server.log' 2>&1 | tail -5
