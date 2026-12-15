set -x
source $HOME/w/src/lib/common.sh
reboot_to_gdm
sleep 20
shot 040a-gdm
kbd_rec_start; mark "web pr connects at GDM"
web_session pr 040 35
rd_keys; server_log_autologin
mark "manual login starts"
mon "sendkey esc"; sleep 2; mon "sendkey ret"; sleep 3
typestr $OSPW; mon "sendkey ret"
sleep 3; mark "manual login typed"
sleep 45
vm_state
shot 040b-desktop
collect_logs 040
