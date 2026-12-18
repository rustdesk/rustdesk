source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Rerun of 080.
for V in base pr; do wtest sway $V main '^RustDesk$'; done
for V in base pr; do wtest sway $V file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@; done
for V in base pr; do wtest sway $V connect 'Remote Desktop' --connect 10.0.2.2:21118 --password @PW@; done
for V in base pr; do adj_test sway $V 0; done
true
