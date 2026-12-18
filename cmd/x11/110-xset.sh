source $HOME/w/src/lib/common.sh
vm 'pacman -S --noconfirm --needed xorg-xset > /dev/null; echo pacman=$?'
sess 'xset s off -dpms; xset q | grep -i -A1 dpms'
