# KDE: RustDesk's ScreenCast request shows xdg-desktop-portal-kde's screen picker (see the DRM VM notes).
share_hook() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 2
    sess 'python3 /usr/local/bin/kde-picker.py focus' 2>&1 | grep -E "^focus|cards" | tail -1
    mon 'sendkey spc' >/dev/null; sleep 0.7
    sess 'python3 /usr/local/bin/kde-picker.py share' 2>&1 | grep -E "^press" | tee /tmp/kp.txt
    grep -q "^press" /tmp/kp.txt && { sleep 2; return; }
  done
  echo "no picker answered"
}
