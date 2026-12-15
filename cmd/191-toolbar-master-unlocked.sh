set -x
source $HOME/w/src/lib/common.sh
# Toolbar Lock Screen on an unlocked desktop, on the build with master's lock_screen() (8e3589b79).
if ! vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so' | grep -q ^c4f364b26b93f12e; then
  vmcp $W/debpr/rustdesk-1.5.5-x86_64.deb root@127.0.0.1:/root/rdpr.deb
  vm 'DEBIAN_FRONTEND=noninteractive dpkg -i /root/rdpr.deb > /tmp/dpkg-rd.log 2>&1; echo dpkg=$?; systemctl restart rustdesk; sleep 20; systemctl is-active rustdesk'
  vm "rustdesk --password $RDPW"; sleep 3
fi
vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so'
cp $W/src/drv/drive.mjs $W/drv/drive.mjs
no_idle_lock; unlock_if_locked; vm_state
kbd_rec_start; mark "toolbar Lock Screen at 8 s on the unlocked desktop, session closed at 20 s"
LOCK_AT=8 AUTOLOGIN=N web_session pr 191 20
grep -E "lock_screen sent" $W/out/web-191.log
sleep 5; vm_state; shot 191a-after-toolbar-lock; rd_keys
mark "password typed by hand, no Esc"
typestr $OSPW; mon "sendkey ret"; sleep 8
lockedhint; shot 191b-after-typing
unlock_if_locked
collect_logs 191
