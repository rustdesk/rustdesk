source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/lock.sh
vm "pacman -Q rustdesk; sha256sum /usr/share/rustdesk/lib/librustdesk.so"
round nightly
