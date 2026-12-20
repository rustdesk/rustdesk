source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# GNOME auto-maximize, master and pr in the same run.
# GNOME auto-maximize: an 800x600 screen, so RustDesk's first 800x600 map covers > 80% of the work area.
vm "$DS e2e-gmode 800 600"; sleep 4
SW=800 SH=600
vm "$DS e2e-gwin -e 'global.display.get_size()'"
qshot gnome-800
for V in base pr; do gauto_test $V; done
# An empty signature counts as absent; a stale one (left in the user's environment by an earlier Hyprland session) is a known limit.
gauto_env pr-empty 'HYPRLAND_INSTANCE_SIGNATURE='
gauto_env pr-stale 'HYPRLAND_INSTANCE_SIGNATURE=0123stale'
vm "$DS e2e-gmode 1600 1000"
true
