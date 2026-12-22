#!/bin/bash
D=$HOME/rt-linux/fixlinux; P=$D/p.sh
for n in fixlinux-l1resp fixlinux-l1rtr fixlinux-l1pa fixlinux-l1pb fixlinux-l1pc fixlinux-l1pp; do
  $P ps -aq --filter "name=^$n\$" | xargs -r $P rm -f -t 0 >/dev/null
done
$P network rm fixlinux-A fixlinux-B fixlinux-C fixlinux-P >/dev/null 2>&1
true
