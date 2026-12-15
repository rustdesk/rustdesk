set -x
source $HOME/w/src/lib/common.sh
# Unlock by hand, then connect with the web client from main: the bug this PR fixes for Linux.
mark "manual unlock"
mon "sendkey esc"; sleep 2; typestr $OSPW; mon "sendkey ret"; sleep 8
vm_state
kbd_rec_start; mark "web main connects to the unlocked desktop"
web_session main 170 40 &
sleep 30; vm_state; shot 170a-during-session
wait
rd_keys; server_log_autologin
collect_logs 170
