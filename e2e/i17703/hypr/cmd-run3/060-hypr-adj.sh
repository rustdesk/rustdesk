source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Hyprland: Display menu > Adjust Window in a tiled remote session (Hyprland maps it maximized).
for V in base pr; do adj_test hypr $V 0; done
true
