#!/bin/bash
# Run as root in the VM: GDM autologin into GNOME, no lock or idle, no welcome dialog, and a tiny
# local extension that turns on unsafe mode (org.gnome.Shell.Eval) and closes the startup overview.
set -x
systemctl disable sddm; systemctl enable gdm
mkdir -p /etc/gdm
printf '[daemon]\nAutomaticLoginEnable=True\nAutomaticLogin=alice\n' > /etc/gdm/custom.conf
mkdir -p /var/lib/AccountsService/users
printf '[User]\nSession=gnome\nSystemAccount=false\n' > /var/lib/AccountsService/users/alice
ls /usr/share/wayland-sessions/
gnome-shell --version
V=$(gnome-shell --version | grep -o '[0-9][0-9]*' | head -1)
U=e2e-unsafe@rustdesk.local
D=/home/alice/.local/share/gnome-shell/extensions/$U
mkdir -p $D
printf '{"uuid":"%s","name":"e2e unsafe mode","description":"e2e harness","shell-version":["%s"]}\n' $U $V > $D/metadata.json
cat > $D/extension.js <<'JS'
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

export default class E2EUnsafe extends Extension {
    enable() {
        global.context.unsafe_mode = true;
        if (Main.layoutManager._startingUp)
            Main.layoutManager.connect('startup-complete', () => Main.overview.hide());
        else
            Main.overview.hide();
    }

    disable() {}
}
JS
chown -R alice:alice /home/alice/.local
sudo -u alice dbus-run-session sh -c "
gsettings set org.gnome.shell enabled-extensions \"['$U']\"
gsettings set org.gnome.shell disable-user-extensions false
gsettings set org.gnome.desktop.session idle-delay 0
gsettings set org.gnome.desktop.screensaver lock-enabled false
gsettings set org.gnome.shell welcome-dialog-last-shown-version '999'
gsettings set org.gnome.mutter auto-maximize true
gsettings get org.gnome.shell enabled-extensions
gsettings get org.gnome.mutter auto-maximize"
