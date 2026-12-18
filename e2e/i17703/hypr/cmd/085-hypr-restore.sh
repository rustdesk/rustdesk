source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
# Same as 050/080, but each run ends with the window's own close button, so the
# second launch restores a saved frame.
vmcp $F/files/hyprland.lua root@127.0.0.1:/tmp/
vm 'install -o alice -g alice -m 644 /tmp/hyprland.lua /home/alice/.config/hypr/hyprland.lua'
hy hyprctl reload; sleep 2
for V in base pr-dart pr-full; do main_test $V restore; done
for V in base pr-full; do sub_test $V restore --file-transfer '10\.0\.2\.2'; done
