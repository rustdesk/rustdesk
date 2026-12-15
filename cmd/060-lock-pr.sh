set -x
source $HOME/w/src/lib/common.sh
vm_state
shot 060a-locked
kbd_rec_start; mark "web pr connects at the lock screen"
web_session pr 060 40 &
sleep 30; vm_state; shot 060b-during-session
wait
rd_keys; server_log_autologin
sleep 10; vm_state
