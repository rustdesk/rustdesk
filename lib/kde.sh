# KDE: RustDesk's ScreenCast request shows xdg-desktop-portal-kde's screen picker (see the DRM VM notes).
# Runs beside the login; the server answers the login only after the portal has a stream.
share_hook() {
  local i
  for i in 1 2 3 4 5 6 7 8; do
    sleep 1
    sess 'python3 /usr/local/bin/kde-share.py Virtual-2' > /tmp/ks.txt 2>&1
    grep -q "^press True" /tmp/ks.txt && { cat /tmp/ks.txt; sleep 2; return; }
  done
  echo "no picker answered"
}

# A locked or blanked session would make every screen check meaningless (KDE locks after 5 min idle).
vm 'loginctl unlock-sessions'
sess_bg inhib 'python3 -c "import dbus,time; b=dbus.SessionBus(); s=b.get_object(\"org.freedesktop.ScreenSaver\",\"/ScreenSaver\"); print(\"inhibit\", s.Inhibit(\"e2e\",\"test\",dbus_interface=\"org.freedesktop.ScreenSaver\"), flush=True); time.sleep(100000)"' 2>/dev/null
mon "mouse_move 5 5" >/dev/null; mon "sendkey shift" >/dev/null; sleep 3
# A CM that exits while the picker waits makes the service restart --server once it ran a minute
# (also on the nightly); a fresh service keeps the scenario's server.
vm 'systemctl restart rustdesk; sleep 12'
