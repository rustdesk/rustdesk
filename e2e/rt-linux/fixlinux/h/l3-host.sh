#!/bin/bash
# L3 (#17399): root --service picks the X display for the seat0 session user (ubuntu, uid 1000).
# A/B: no DISPLAY from session, logind or w; C: logind names :0; D: the user owns a display too;
# E: as A, but bob's X server needs a cookie; F: only bob's X server, on :0;
# G: the user's own rootless :7 sorted after bob's :5, no root server; H: only a root X server on :0;
# I: only bob's X server, on :5; J: the session user is ubuntu2, an alias of uid 1000 that `ls` prints as ubuntu,
#    with root :0, the session's own :5 and bob's :7.
CASE=$1
mkdir -p -m 1777 /tmp/.X11-unix
case $CASE in
  A) ROOT=0; BOB=5; OWN=; DISP= ;;
  B) ROOT=7; BOB=3; OWN=; DISP= ;;
  C) ROOT=0; BOB=5; OWN=; DISP=:0 ;;
  D) ROOT=0; BOB=5; OWN=2; DISP= ;;
  E) ROOT=0; BOB=5; OWN=; DISP=; BOBAUTH=-auth\ /home/bob/.Xauthority ;;
  F) ROOT=; BOB=0; OWN=; DISP= ;;
  G) ROOT=; BOB=5; OWN=7; DISP= ;;
  H) ROOT=0; BOB=; OWN=; DISP= ;;
  I) ROOT=; BOB=5; OWN=; DISP= ;;
  J) ROOT=0; BOB=7; OWN=5; DISP= ;;
esac
# E: bob's X server requires an MIT cookie, as a real per-user Xorg does.
if [ "$CASE" = E ]; then
  python3 -c 'import os,socket,struct
def f(b): return struct.pack(">H",len(b))+b
open("/home/bob/.Xauthority","wb").write(struct.pack(">H",256)+f(socket.gethostname().encode())+f(b"5")+f(b"MIT-MAGIC-COOKIE-1")+f(os.urandom(16)))'
  chown bob: /home/bob/.Xauthority; chmod 600 /home/bob/.Xauthority
fi
USERN=ubuntu
if [ "$CASE" = J ]; then
  useradd -o -u 1000 -g 1000 -d /home/ubuntu -M -s /bin/bash ubuntu2
  USERN=ubuntu2
fi
printf 'SID=c1\nUIDN=1000\nUSERN=%s\nTYPE=x11\nDISP=%s\n' "$USERN" "$DISP" > /etc/fakelogin
[ -n "$ROOT" ] && Xvfb :$ROOT -screen 0 1024x768x24 -nolisten tcp >/tmp/xvfb-root.log 2>&1 &
[ -n "$BOB" ] && sudo -u bob Xvfb :$BOB -screen 0 1600x900x24 -nolisten tcp ${BOBAUTH:-} >/tmp/xvfb-bob.log 2>&1 &
[ -n "$OWN" ] && sudo -u ubuntu Xvfb :$OWN -screen 0 1280x720x24 -nolisten tcp >/tmp/xvfb-own.log 2>&1 &
sleep 2
for u in root ubuntu; do
  h=$(getent passwd $u | cut -d: -f6); mkdir -p $h/.config/rustdesk
  printf "id = '700000031'\npassword = '%s'\n" "$RD_PW" > $h/.config/rustdesk/RustDesk.toml
  printf "rendezvous_server = '127.0.0.1'\n\n[options]\ncustom-rendezvous-server = '127.0.0.1'\ndirect-server = 'Y'\n" > $h/.config/rustdesk/RustDesk2.toml
  chown -R $u: $h/.config
done
exec /usr/bin/rustdesk --service
