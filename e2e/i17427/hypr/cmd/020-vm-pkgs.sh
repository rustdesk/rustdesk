set -x
source $HOME/w/src/e2e/i17427/hypr/lib.sh
cd $W
vm 'pacman -Syu --noconfirm --needed hyprland sddm wtype wev foot grim jq python python-gobject gtk3 mesa \
  xdotool libva gstreamer gst-plugins-base-libs pam alsa-lib libpulse libxtst libxfixes libxcb libayatana-appindicator \
  dbus libinput > /tmp/pacman.log 2>&1; echo pacman=$?; tail -3 /tmp/pacman.log'
vm 'pacman -Q hyprland sddm wtype mesa gtk3 wayland linux; ls /usr/share/wayland-sessions/'
# How this Hyprland's Lua config declares binds.
vm 'ls /usr/share/hypr/; f=$(ls /usr/share/hypr/*.lua 2>/dev/null | head -1); echo "default config: $f"; grep -n -i "bind\|exec\|hl\.on" "$f" | head -60'
vm 'grep -rn -i "inhibit" /usr/share/hypr/ 2>/dev/null | head; hyprctl version 2>/dev/null | head -3 || Hyprland --version | head -3'
