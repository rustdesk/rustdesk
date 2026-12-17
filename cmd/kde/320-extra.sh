source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=kde
source $HOME/w/src/lib/kde.sh
vm 'cat > /tmp/ovr.py <<"PY"
import time, Xlib.display, Xlib.X
d = Xlib.display.Display(); s = d.screen()
w = s.root.create_window(100, 100, 1500, 900, 0, s.root_depth, background_pixel=s.white_pixel, override_redirect=True)
w.map(); d.flush(); time.sleep(8)
PY'
echo "### windows that stack high while privacy mode is on"
rc_start stack
rc login; share_hook; rc on; sleep 1; screen stack-on
sess_bg ovr 'DISPLAY=:1 python3 /tmp/ovr.py'; sleep 3; screen stack-x11popup
sess 'notify-send -u critical e2e "a notification above everything"'; sleep 2; screen stack-notify
rc shot stack-remote
rc off; sleep 6; screen stack-off
rc_end
sess 'qdbus6 org.kde.KWin /Effects org.kde.kwin.Effects.loadedEffects' | tr '\n' ' ' | grep -o -E "overview|windowview|tileseditor|highlightwindow" | sort | tr '\n' ' '; echo "<- effects loaded after off"
echo "### DRM capture: KWin privacy mode is not offered"
vm "rustdesk --option allow-drm-capture Y"; sleep 15
rc_start drm
rc login
rc_end
vm "rustdesk --option allow-drm-capture N"; sleep 15
rdlogs "Privacy mode" 6
