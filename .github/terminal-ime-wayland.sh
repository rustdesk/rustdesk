#!/bin/bash
# Wayland variant of the terminal IME e2e: the controller runs as a native
# Wayland client on headless sway, the peer --server on its own Xvfb.
set -euo pipefail
umask 077
app=$1/rustdesk
label=$2
im=$3
export LANG=C.UTF-8 LIBGL_ALWAYS_SOFTWARE=1
export XDG_RUNTIME_DIR=$(mktemp -d)
export XDG_CONFIG_HOME=$HOME/.config
unset DISPLAY WAYLAND_DISPLAY GTK_IM_MODULE XMODIFIERS
dir=$(mktemp -d)
pw=$(openssl rand -hex 12)
rm -rf ~/.config/rustdesk ~/.config/fcitx5 ~/.local/share/logs/RustDesk
mkdir -p ~/.config/{rustdesk,fcitx5}
cat > ~/.config/fcitx5/profile <<'PROFILE'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=pinyin
Layout=

[GroupOrder]
0=Default
PROFILE
printf "password = '%s'\n" "$pw" > ~/.config/rustdesk/RustDesk.toml
cat > ~/.config/rustdesk/RustDesk2.toml <<'CONFIG'
[options]
direct-server = 'Y'
custom-rendezvous-server = '127.0.0.1'
enable-terminal = 'Y'
enable-lan-discovery = 'N'
verification-method = 'use-permanent-password'
CONFIG
shot() {
  local geom
  geom=$(swaymsg -t get_tree | jq -r --arg w "${1:-600x280}" '[.. | objects | select(.type=="con" and .pid!=null and ((.name // "") | test("Terminal|127\\.0\\.0\\.1")))] | last | "\(.rect.x),\(.rect.y) \($w)"')
  grim -g "$geom" - | openssl smime -encrypt -aes256 -binary -outform DER -out "/tmp/rd-wl-$im-$label${2:-}.enc" .github/e2e-wl.crt
}
diagnose() {
  local st=$?
  echo "exit status $st"
  echo "RustDesk processes $(pgrep -cx rustdesk || true)"
  for pattern in 'Password Wrong' 'No permission' 'Failed to' 'Connection Error' 'error while loading' 'undefined symbol' 'exception' 'panic'; do
    echo "Occurrences of $pattern $(grep -rioh "$pattern" "$dir/client" "$dir/server" ~/.local/share/logs/RustDesk 2>/dev/null | wc -l)"
  done
  if [ -n "${SWAYSOCK:-}" ]; then
    swaymsg -t get_tree | jq -r '.. | objects | select(.type=="con" and .pid!=null) | "window app_id=\(.app_id) focused=\(.focused) rect=\(.rect.width)x\(.rect.height)"' | sed -E 's/[0-9a-f]{9,}/***/g' || true
    [ "$st" = 0 ] || shot 1440x900 -fail || true
  fi
  echo "fcitx5 log lines $(wc -l < "$dir/fcitx")"
  grep -iE 'wayland|waylandim|error|fail' "$dir/fcitx" | sed -E 's/[0-9]{6,}/***/g' | head -20 || true
  echo "sway errors"; grep -E '\[ERROR\]' "$dir/sway" | head -10 || true
  echo "client text-input-v3 enable $(grep -c 'zwp_text_input_v3[#@][0-9]*\.enable(' "$dir/client" || true)"
  echo "client text-input-v3 commit_string $(grep -c 'zwp_text_input_v3[#@][0-9]*\.commit_string(' "$dir/client" || true)"
  echo "client text-input-v3 preedit_string $(grep -c 'zwp_text_input_v3[#@][0-9]*\.preedit_string(' "$dir/client" || true)"
  echo "client text-input-v3 done $(grep -c 'zwp_text_input_v3[#@][0-9]*\.done(' "$dir/client" || true)"
}
trap diagnose EXIT

Xvfb :99 -screen 0 1280x800x24 >"$dir/xvfb" 2>&1 &
cat > "$dir/sway.conf" <<'SWAY'
xwayland disable
output HEADLESS-1 resolution 1440x900 position 0 0
default_border none
focus_follows_mouse no
input * repeat_delay 250
input * repeat_rate 32
SWAY
WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman sway -c "$dir/sway.conf" >"$dir/sway" 2>&1 &
for i in {1..40}; do
  sock=$(ls "$XDG_RUNTIME_DIR" | grep -E '^wayland-[0-9]+$' | head -1 || true)
  [ -n "$sock" ] && break
  sleep .25
done
export WAYLAND_DISPLAY=$sock
export SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock)
swaymsg -t get_version | jq -r .human_readable
wtype -k Shift_L -s 86400000 &
fcitx5 -D >"$dir/fcitx" 2>&1 &
sleep 2

DISPLAY=:99 GDK_BACKEND=x11 XDG_SESSION_TYPE=x11 WAYLAND_DISPLAY= "$app" --server >"$dir/server" 2>&1 &
for i in {1..40}; do
  if ss -ltn | grep -q ':21118 '; then break; fi
  sleep .5
done
ss -ltn | grep -q ':21118 ' || { echo 'server not ready'; exit 1; }
echo 'direct server ready'

GTK_IM_MODULE=$im GDK_BACKEND=wayland XDG_SESSION_TYPE=wayland WAYLAND_DEBUG=client \
  "$app" --terminal 127.0.0.1:21118 --password "$pw" >"$dir/client" 2>&1 &
for i in {1..70}; do
  n=$(swaymsg -t get_tree | jq '[.. | objects | select(.type=="con" and .pid!=null and ((.name // "") | test("Terminal|127\\.0\\.0\\.1")))] | length')
  [ "$n" -gt 0 ] && break
  sleep .5
done
[ "$n" -gt 0 ] || { echo 'terminal window missing'; exit 1; }
echo "terminal window opened on Wayland, GTK_IM_MODULE=$im"
sleep 5
read -r wx wy < <(swaymsg -t get_tree | jq -r '[.. | objects | select(.type=="con" and .pid!=null and ((.name // "") | test("Terminal|127\\.0\\.0\\.1")))] | last | "\(.rect.x) \(.rect.y)"')
click() {
  swaymsg -q seat seat0 cursor set $((wx + $1)) $((wy + $2))
  wlrctl pointer move 1 1
  sleep .1
  wlrctl pointer click "${3:-left}"
}
click 220 180
sleep 1
fcitx5-remote -c || true
sleep .5
capture=/tmp/rd-input-$im-$label
printf '%s' "clear; cat > $capture" | wl-copy
sleep .5
wtype -M ctrl -M shift -k v -m shift -m ctrl
sleep .4
wtype -k Return
sleep 1
if [ ! -f "$capture" ]; then
  echo 'shell input not ready'
  shot 600x280 -setup
  exit 1
fi
echo 'remote PTY accepted command'
fcitx5-remote -o
fcitx5-remote -s pinyin
sleep 1
echo "active input method $(fcitx5-remote -n)"
[[ "$(fcitx5-remote -n)" = pinyin ]]
for word in nihao nihao weishenme ni; do
  wtype -d 110 "$word"
  sleep .3
  wtype -k space
  sleep .5
  wtype -k Return
  sleep .3
done
fcitx5-remote -c
sleep .5
swaymsg -q seat seat0 cursor set $((wx + 390)) $((wy + 300))
wlrctl pointer move 1 1
sleep .3
shot 475x200
wtype -d 35 'apple111'
sleep .4
wtype -k Return
printf 'copy' | wl-copy
sleep .3
click 390 300 right
sleep .12
wlrctl pointer click right
sleep .6
wtype -k Return
sleep .4
wtype -M ctrl -M shift -k v -m shift -m ctrl
sleep .3
wtype -M ctrl -M shift -k v -m shift -m ctrl
sleep .4
wtype -k Return
sleep .4
wtype -d 10 'kkkkkkkkkkkkkkkk'
sleep .3
wtype -k Return
sleep .3
wtype -P k -s 1250 -p k
sleep .4
wtype -k Return
sleep .4
for i in {1..6}; do
  wtype -d 35 'apple111'
  wtype -k Return
  sleep .3
done
wtype -k Return
sleep .4
wtype -M ctrl -k d -m ctrl
sleep .5
python3 - "$capture" "$label" <<'PY'
import sys, pathlib
s = pathlib.Path(sys.argv[1]).read_text()
lines = s.splitlines()
want = ['你好', '你好', '为什么', '你', 'apple111', 'copycopy', 'copycopy', 'k' * 16]
for text, line in zip(want, lines):
    print(f'input {text}: {line.count(text)} occurrences, {len(line)} chars')
print('line count', len(lines))
print('first inputs', [(l if set(l) <= set('你好为什么aple1coyk') else 'other') for l in lines[:9]])
held = lines[len(want)] if len(lines) > len(want) else ''
print('held key chars', len(held), 'all k' if held and set(held) == {'k'} else 'other')
burst = lines[len(want) + 1:]
print('immediate enter lines', [(l if set(l) <= set('aple1') else 'other') for l in burst])
print('immediate enter chars correct:', ''.join(burst) == 'apple111' * 6)
dup = any(x.count(t) > 1 for t, x in zip(want[:4], lines))
print('duplicate Chinese commit:', dup)
if sys.argv[2] == 'fixed':
    assert lines[:len(want)] == want, 'unexpected shell input'
    assert held and set(held) == {'k'} and len(held) >= 2, 'auto repeat missing'
    assert ''.join(burst) == 'apple111' * 6, 'unexpected immediate enter sequence'
    print('All input matched in peer shell')
PY
