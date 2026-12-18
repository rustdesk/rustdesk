source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
vmcp $F/files/hyprland-suppress.lua root@127.0.0.1:/tmp/
vm 'install -o alice -g alice -m 644 /tmp/hyprland-suppress.lua /home/alice/.config/hypr/hyprland.lua'
hy hyprctl reload; sleep 2
for V in base pr-dart pr-full; do main_test $V suppress; done
