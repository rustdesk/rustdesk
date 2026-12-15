set -x
source $HOME/w/src/lib/common.sh
# Control for the toolbar Lock Screen action on the build with master's lock_screen() (#17536, 8e3589b79).
cp $W/src/drv/drive.mjs $W/drv/drive.mjs
vm_state
kbd_rec_start; mark "toolbar Lock Screen at 8 s, session closed at 20 s"
LOCK_AT=8 AUTOLOGIN=N web_session pr 185 20
grep -E "lock_screen sent" $W/out/web-185.log
sleep 5
vm_state
shot 185a-after-toolbar-lock
rd_keys
mark "password typed by hand, no Esc"
typestr $OSPW; mon "sendkey ret"; sleep 8
vm_state
shot 185b-after-typing
if vm 'loginctl show-session $(loginctl list-sessions --no-legend | awk "\$4==\"seat0\"{print \$1}" | head -1) -p LockedHint' | grep -q yes; then
  mark "Esc, then the password"; mon "sendkey esc"; sleep 3; typestr $OSPW; mon "sendkey ret"; sleep 8; vm_state
fi
collect_logs 185
