set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
rd_procs
run_case default base
log_lines base-default
vm 'journalctl -u rustdesk --no-pager --since "-10min" | grep -E "Wayland|wayland|drm|DRM|uinput|Connection (opened|closed)|Change permission|Fixed" | grep -vE "audit|register_pk" | tail -40' | sed -E 's/\b[0-9]{9,10}\b/<id>/g' | cut -c1-300 > $W/out/journal-base-default.txt
