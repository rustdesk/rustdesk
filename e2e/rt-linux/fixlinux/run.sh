#!/bin/bash
D=$HOME/rt-linux/fixlinux
log=$1; shift
nice -n 19 $D/p.sh run --rm -v $D:/work fixlinux-build bash /work/in.sh "$1" > $D/logs/$log 2>&1
echo "exit=$?" >> $D/logs/$log
