source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/edge.sh
cd $W
for v in base pr; do edge_test $v; done
seal edge-050
true
