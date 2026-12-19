set -x
source $HOME/w/src/e2e/i17719/common.sh
# Autologin into the Plasma Wayland session, then the same case inside it.
vm 'mkdir -p /etc/sddm.conf.d; ls /usr/share/wayland-sessions; s=$(ls /usr/share/wayland-sessions | grep -m1 -E "^plasma" | sed "s/.desktop$//"); printf "[Autologin]\nUser=alice\nSession=$s\nRelogin=false\n" > /etc/sddm.conf.d/zz-e2e-autologin.conf; cat /etc/sddm.conf.d/zz-e2e-autologin.conf; systemctl restart sddm'
sleep 45
vm_state
bash $E/case.sh base-session
