set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
PKGS="hyprland sddm foot grim jq python python-gobject gtk3 mesa xdotool libva gstreamer gst-plugins-base-libs pam alsa-lib libpulse libxtst libxfixes libxcb libayatana-appindicator dbus libinput xorg-server-xvfb openbox xorg-xprop xorg-xwininfo imagemagick sway plasma-desktop gnome-shell gnome-session gnome-settings-daemon gdm"
vm "pacman -Syu --noconfirm --needed $PKGS > /tmp/pacman.log 2>&1; echo pacman=\$?; tail -3 /tmp/pacman.log"
# The reporter runs Hyprland 0.57.2; pin the whole system to the archive snapshot that has it if the mirror moved on.
if ! vm 'pacman -Q hyprland' | grep -q ' 0\.57\.2-'; then
  vm "echo 'Server=https://archive.archlinux.org/repos/2026/12/17/\$repo/os/\$arch' > /etc/pacman.d/mirrorlist; pacman -Syyuu --noconfirm --needed $PKGS > /tmp/pacman2.log 2>&1; echo pacman2=\$?; tail -3 /tmp/pacman2.log"
fi
vm 'pacman -Q hyprland sway wlroots0.19 wlroots0.20 kwin plasma-workspace gnome-shell mutter gdm gtk3 wayland mesa linux 2>&1'
