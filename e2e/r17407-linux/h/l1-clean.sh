#!/bin/bash
D=$HOME/rd-r17407-linux; P=$D/p.sh
for n in l1resp l1rtr l1pa l1pb l1pc l1pp; do $P ps -aq --filter "name=^$n\$" | xargs -r $P rm -f -t 0 >/dev/null; done
$P network rm rdA rdB rdC rdP >/dev/null 2>&1
$P ps -a; $P network ls
