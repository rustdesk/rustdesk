#!/bin/bash
# x.sh start <variant> <id> <pw> | copy <variant> | log <variant> | shot <variant> | stop <variant>
set -u
D=$HOME/rt-win; P=$D/h/p.sh; V=$2; C=rtwin-lx-$V
case $1 in
start)
  IP=$(cat $D/srv/ip.txt); KEY=$(cat $D/srv/amd64/id_ed25519.pub)
  $P rm -f -t 0 $C >/dev/null 2>&1
  $P run -d --name $C --network host --device /dev/fuse -e RD_ID="$3" -e RD_PW="$4" -e RS="$IP:32416" \
    -e RR="$IP:32417" -e KEY="$KEY" -e DISP=$([ $V = base ] && echo 87 || echo 88) -v $D/h:/h:ro localhost/rtwin-lx bash /h/ctl.sh >/dev/null
  echo started $C ;;
copy)
  DISP=$([ $V = base ] && echo 87 || echo 88)
  $P exec -d -u ubuntu $C sh -c "DISPLAY=:$DISP GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /h/clipset.py text/uri-list=/w/uris x-special/gnome-copied-files=/w/gnome > /tmp/clipset.log 2>&1"
  sleep 3; $P exec $C sh -c "cat /tmp/clipset.log; DISPLAY=:$DISP timeout 5 xclip -selection clipboard -o -t TARGETS" ;;
log)
  $P exec $C sh -c 'grep -a -h -i "file\|clip\|format\|connect\|relay\|error" /home/ubuntu/.local/share/logs/RustDesk/*/*.log 2>/dev/null | cut -c1-230 | tail -${3:-40}' | sed -E 's/\b[0-9]{9,10}\b/<id>/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g' ;;
shot)
  DISP=$([ $V = base ] && echo 87 || echo 88)
  $P exec $C sh -c "DISPLAY=:$DISP import -window root /tmp/shot.png" && $P cp $C:/tmp/shot.png $D/shot-$V.png && echo $D/shot-$V.png ;;
stop)
  $P rm -f -t 0 $C ;;
esac
