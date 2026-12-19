# $1 = modetest driver name, $2 = card path, $3 = debugfs dri index, $4 = fourcc. Puts a modetest
# SMPTE pattern in that format on the first connected output and grabs it through each libdrmtap.
source $HOME/w/src/e2e/i17719/common.sh
drv=$1; card=$2; di=$3; fmt=$4
vm "conn=\$(modetest -M $drv -c | awk '/\\tconnected/ {print \$1; exit}'); echo conn=\$conn
    (sleep 14) | modetest -M $drv -s \$conn:#0@$fmt > /tmp/mt-$drv-$fmt.log 2>&1 &
    sleep 4; st=\$(grep -m1 -oE 'format=[A-Z0-9]+ [a-z-]+' /sys/kernel/debug/dri/$di/state)
    for l in 0.6.4 0.6.5; do echo \"RESULT $drv $fmt scanout(\$st) lib \$l: \$(/root/e2e/bx24probe /usr/lib/rustdesk/libdrmtap.so.\$l $card 0)\"; done
    sleep 12; head -4 /tmp/mt-$drv-$fmt.log" | tee -a $W/out/fmt-cases.txt
