source $HOME/w/src/lib/common.sh
source $HOME/w/src/lib/privacy.sh
DE=gnome
echo '### PR head (d64a4d615), SetCrtcGamma backend, the nightly unit'
legacy_lib lp-fix.diff || exit 1
stopped legacy-head stop; restore_rd stop lib-legacy.so
stopped legacy-head pacman; restore_rd pacman lib-legacy.so
