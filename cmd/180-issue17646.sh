set -x
source $HOME/w/src/lib/common.sh
# rustdesk/rustdesk#17646: a session ending while the screen is already locked injects Super+L.
cp $W/src/drv/drive.mjs $W/drv/drive.mjs
vm_state
shot 180a-locked-before
kbd_rec_start; mark "web session at the lock screen, Auto Login off, then closed"
AUTOLOGIN=N web_session pr 180 15
sleep 5
shot 180b-after-close
rd_keys
mark "password typed by hand, no Esc"
typestr $OSPW; mon "sendkey ret"; sleep 8
vm_state
shot 180c-after-typing
mark "Esc, then the password"
mon "sendkey esc"; sleep 3; typestr $OSPW; mon "sendkey ret"; sleep 8
vm_state
shot 180d-after-esc-and-typing
collect_logs 180
