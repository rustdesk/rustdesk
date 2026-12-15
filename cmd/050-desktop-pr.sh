set -x
source $HOME/w/src/lib/common.sh
vm_state
kbd_rec_start; mark "web pr connects to the unlocked desktop"
web_session pr 050 40 &
sleep 30; vm_state; shot 050a-during-session
wait
rd_keys; server_log_autologin
sleep 10; vm_state; shot 050b-after-close
