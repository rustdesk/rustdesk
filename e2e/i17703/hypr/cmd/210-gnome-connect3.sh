source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Remote-session window on GNOME, with the shortcuts-inhibit dialog answered (cmd/140 had it open).
for V in base pr; do wtest gnome $V connect 'Remote Desktop' --connect 10.0.2.2:21118 --password @PW@; done
for V in base pr; do adj_test gnome $V 1; done
true
