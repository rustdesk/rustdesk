# $1 = tag. One session from the runner's controller: 45 s, then screenshots of both ends and the
# capture lines the host logged during it.
source $HOME/w/src/e2e/i17719/common.sh
tag=$1
vm 'python3 /root/e2e/ld.py mark'
start_ctl 45
shot_ctl $tag
shot_vm $tag
cap_lines > $W/out/$tag-cap.log
alive=$(pgrep -f "[c]tl/usr/share/rustdesk/rustdesk" >/dev/null && echo yes || echo no)
stop_ctl
vm 'python3 /root/e2e/ld.py show' | redact > $W/out/$tag-all.log
drmok=$(grep -cE "first frame" $W/out/$tag-cap.log)
unsup=$(grep -cE "unsupported DRM scanout format|not BGRA-compatible" $W/out/$tag-cap.log)
portal=$(grep -cE "Wayland portal|pipewire|PipeWire" $W/out/$tag-cap.log)
fourcc=$(grep -oE "fourcc 0x[0-9a-f]+" $W/out/$tag-all.log | sort | uniq -c | tr '\n' ' ')
lib=$(vm 'readlink /usr/lib/rustdesk/libdrmtap.so.0')
echo "RESULT $tag: ctl_alive=$alive lib=$lib drm_first_frame_lines=$drmok unsupported_format_lines=$unsup portal_lines=$portal fourcc_seen=[$fourcc]"
grep -E "first frame|unsupported|not BGRA|capture error" $W/out/$tag-cap.log | sed -E 's/^\[[0-9-]+ //' | head -6 | sed "s/^/RESULT $tag   /"
