source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
cd $W
for V in base pr-dart pr-full; do main_test $V tiled; done
