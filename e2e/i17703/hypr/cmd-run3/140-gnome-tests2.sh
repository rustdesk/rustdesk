source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Rerun of 120 (it ran without /tmp/e2e after the reboot).
vm "$DS e2e-gwin -e 'Main.overview.hide()'"
for V in base pr; do wtest gnome $V main '^RustDesk$'; done
for V in base pr; do wtest gnome $V file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@; done
for V in base pr; do wtest gnome $V connect 'Remote Desktop' --connect 10.0.2.2:21118 --password @PW@; done
for V in base pr; do adj_test gnome $V 1; done
true
