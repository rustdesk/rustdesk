source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Rerun of 100.
# KDE: maximize the remote session with the title-bar button, then Adjust Window.
for V in base pr; do adj_test kde $V 1; done
true
