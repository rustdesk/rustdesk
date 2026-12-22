#!/bin/bash
# xorg.sh <width> <height>: as container root, start a real Xorg server (xfree86 DDX, dummy video driver,
# DefaultDepth 16) on :99 with one hand-written modeline of exactly <width>x<height> (cvt would round the
# width to a multiple of 8).
W=$1; H=$2
HT=$((W + 320)); VT=$((H + 30))
CLK=$(python3 -c "print(f'{$HT*$VT*60/1e6:.2f}')")
pkill -x Xorg; for i in $(seq 1 20); do pgrep -x Xorg >/dev/null || break; sleep 0.5; done
mkdir -p -m 1777 /tmp/.X11-unix
cat > /work/xorg16.conf <<CONF
Section "ServerFlags"
  Option "AutoAddDevices" "false"
  Option "AutoEnableDevices" "false"
  Option "DontVTSwitch" "true"
EndSection
Section "Device"
  Identifier "dummy"
  Driver "dummy"
  VideoRam 16384
EndSection
Section "Monitor"
  Identifier "mon"
  HorizSync 1.0-2000.0
  VertRefresh 1.0-500.0
  Modeline "${W}x${H}" $CLK $W $((W + 48)) $((W + 160)) $HT $H $((H + 3)) $((H + 9)) $VT
EndSection
Section "Screen"
  Identifier "screen"
  Device "dummy"
  Monitor "mon"
  DefaultDepth 16
  SubSection "Display"
    Depth 16
    Modes "${W}x${H}"
    Virtual $W $H
  EndSubSection
EndSection
CONF
setsid /usr/lib/xorg/Xorg :99 -config /work/xorg16.conf -noreset -nolisten tcp -logfile /work/Xorg.log </dev/null >/work/xorg.out 2>&1 &
for i in $(seq 1 30); do [ -S /tmp/.X11-unix/X99 ] && break; sleep 0.5; done
sleep 1
x=$(pgrep -o -x Xorg); echo "Xorg pid $x user $(ps -o user= -p "$x") $(/usr/lib/xorg/Xorg -version 2>&1 | grep -m1 "X.Org X Server") driver $(dpkg-query -W -f '${Package} ${Version}' xserver-xorg-video-dummy)"
