source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
envcheck ds
wtest sway pr main '^RustDesk$'
wtest sway pr connect 'Remote Desktop' --connect 10.0.2.2:21118 --password @PW@
adj_test sway pr 0
true
