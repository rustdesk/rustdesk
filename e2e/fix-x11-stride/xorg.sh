#!/bin/bash
# xorg.sh <width> <height> [<width2> <height2>]: as container root, start a real Xorg server (xfree86 DDX, dummy
# video driver, DefaultDepth $DEPTH, default 16) on :99 with hand-written modelines of exactly those sizes (cvt
# would round the width to a multiple of 8). The first size is used at start; the second one is there for
# `xrandr --output DUMMY0 --mode <w2>x<h2>` while a session is open.
W=$1; H=$2; W2=${3:-$1}; H2=${4:-$2}; DEPTH=${DEPTH:-16}
ml() { local w=$1 h=$2 ht=$(($1 + 320)) vt=$(($2 + 30)); echo "Modeline \"${w}x${h}\" $(python3 -c "print(f'{$ht*$vt*60/1e6:.2f}')") $w $((w + 48)) $((w + 160)) $ht $h $((h + 3)) $((h + 9)) $vt"; }
pkill -x Xorg; for i in $(seq 1 20); do pgrep -x Xorg >/dev/null || break; sleep 0.5; done
mkdir -p -m 1777 /tmp/.X11-unix
MODES="\"${W}x${H}\""; [ "${W2}x${H2}" != "${W}x${H}" ] && MODES="$MODES \"${W2}x${H2}\""
cat > /work/xorg.conf <<CONF
Section "ServerFlags"
  Option "AutoAddDevices" "false"
  Option "AutoEnableDevices" "false"
  Option "DontVTSwitch" "true"
EndSection
Section "Device"
  Identifier "dummy"
  Driver "dummy"
  VideoRam 32768
EndSection
Section "Monitor"
  Identifier "mon"
  HorizSync 1.0-2000.0
  VertRefresh 1.0-500.0
  $(ml $W $H)
  $(ml $W2 $H2)
EndSection
Section "Screen"
  Identifier "screen"
  Device "dummy"
  Monitor "mon"
  DefaultDepth $DEPTH
  SubSection "Display"
    Depth $DEPTH
    Modes $MODES
    Virtual $(( W > W2 ? W : W2 )) $(( H > H2 ? H : H2 ))
  EndSubSection
EndSection
CONF
setsid /usr/lib/xorg/Xorg :99 -config /work/xorg.conf -noreset -nolisten tcp -logfile /work/Xorg.log </dev/null >/work/xorg.out 2>&1 &
for i in $(seq 1 30); do [ -S /tmp/.X11-unix/X99 ] && break; sleep 0.5; done
sleep 1
x=$(pgrep -o -x Xorg); echo "Xorg pid $x user $(ps -o user= -p "$x") $(/usr/lib/xorg/Xorg -version 2>&1 | grep -m1 "X.Org X Server") driver $(dpkg-query -W -f '${Package} ${Version}' xserver-xorg-video-dummy) depth $DEPTH"
