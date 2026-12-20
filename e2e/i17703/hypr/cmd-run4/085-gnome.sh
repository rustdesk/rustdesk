source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
vm "$DS e2e-gwin -e 'Main.overview.hide()'"
envcheck ds
gnome_allow
wtest gnome pr main '^RustDesk$'
wtest gnome pr connect 'Remote Desktop' --connect 10.0.2.2:21118 --password @PW@
adj_test gnome pr 1
true
