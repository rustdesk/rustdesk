source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $W/rdpw root@127.0.0.1:/tmp/e2e/pw
vm 'chown alice:alice /tmp/e2e/pw; chmod 600 /tmp/e2e/pw'
vm "$KD sh -c 'echo WAYLAND_DISPLAY=\$WAYLAND_DISPLAY'"
for V in base pr; do kde_test $V main '^RustDesk$'; done
for V in base pr; do kde_test $V file-transfer 'File Transfer' --file-transfer 10.0.2.2:21118 --password @PW@; done
