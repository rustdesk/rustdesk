source $HOME/w/src/lib/common.sh
# What a real install has: the tray (autostarted) and the session's portal, which is where the
# service reads DISPLAY, XAUTHORITY and WAYLAND_DISPLAY from.
vmcp $F/lockwatch.py root@127.0.0.1:/usr/local/bin/; vm 'chmod 755 /usr/local/bin/lockwatch.py'
sess 'systemctl --user start xdg-desktop-portal' 2>&1 | tail -1
# SDDM keeps the cookie in /tmp/xauth_*, which the service finds through no process of this
# openbox session; its fallback is ~/.Xauthority.
sess 'cp "$XAUTHORITY" ~/.Xauthority; ls -l ~/.Xauthority'
# The X server blanks (DPMS) after 10 idle minutes, which stops the VKMS CRTC.
sess 'xset s off -dpms; xset q | grep -i -A1 dpms'
sess_bg tray '/usr/share/rustdesk/rustdesk --tray'; sleep 5
vm 'systemctl restart rustdesk; sleep 12; pgrep -a -f "[r]ustdesk --"; ss -ltnp | grep -c 21118'
vm 'pid=$(pgrep -f "^/usr/share/rustdesk/rustdesk --server" | head -1); tr "\0" "\n" < /proc/$pid/environ | grep -E "^(DISPLAY|XAUTHORITY|WAYLAND_DISPLAY)="'
