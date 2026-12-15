set -x
source $HOME/w/src/lib/common.sh
cd $W
# rustdesk/rustdesk#17647's CI build, unmodified.
RUN=49589701077; ART=rustdesk-1.5.5-x86_64.deb
for i in $(seq 1 100); do
  gh api repos/rustdesk/rustdesk/actions/runs/$RUN/artifacts --jq '.artifacts[].name' 2>/dev/null | grep -qx "$ART" && break; sleep 120
done
rm -rf $W/debfix; gh run download $RUN -R rustdesk/rustdesk -n $ART -D $W/debfix || exit 1
gh api repos/rustdesk/rustdesk/actions/runs/$RUN --jq '"run \(.id) head \(.head_sha)"'
sha256sum $W/debfix/*.deb
vmcp $W/debfix/$ART root@127.0.0.1:/root/rdfix.deb
# Same version as the installed build, so dpkg -i rather than apt.
vm 'DEBIAN_FRONTEND=noninteractive dpkg -i /root/rdfix.deb > /tmp/dpkg-rd.log 2>&1; echo dpkg=$?; tail -2 /tmp/dpkg-rd.log; sleep 10; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
dpkg-deb --fsys-tarfile $W/debfix/$ART | tar -xO ./usr/share/rustdesk/lib/librustdesk.so | sha256sum
vm 'systemctl restart rustdesk; sleep 20; systemctl is-active rustdesk'
vm "rustdesk --password $RDPW"; sleep 3
vm 'grep -E "rendezvous|drm" /root/.config/rustdesk/RustDesk2.toml'
cp $W/src/drv/drive.mjs $W/drv/drive.mjs
lockedhint() { vm 'loginctl show-session $(loginctl list-sessions --no-legend | awk "\$4==\"seat0\"{print \$1}" | head -1) -p LockedHint'; }

vm_state
kbd_rec_start; mark "A: unlocked desktop, session closed"
AUTOLOGIN=N web_session pr 190 15
sleep 5; vm_state; shot 190a-unlocked-then-closed; rd_keys

kbd_rec_start; mark "B: lock screen, session closed"
AUTOLOGIN=N web_session pr 191 15
sleep 5; shot 190b-locked-then-closed; rd_keys
mark "B: password typed by hand, no Esc"
typestr $OSPW; mon "sendkey ret"; sleep 8
vm_state; shot 190c-after-typing

kbd_rec_start; mark "C: toolbar Lock Screen at 8 s, session closed at 20 s"
LOCK_AT=8 AUTOLOGIN=N web_session pr 192 20
grep -E "lock_screen sent" $W/out/web-192.log
sleep 5; vm_state; shot 190d-after-toolbar-lock; rd_keys
mark "C: password typed by hand, no Esc"
typestr $OSPW; mon "sendkey ret"; sleep 8
vm_state; shot 190e-after-typing
if lockedhint | grep -q yes; then mark "C: Esc, then the password"; mon "sendkey esc"; sleep 3; typestr $OSPW; mon "sendkey ret"; sleep 8; vm_state; fi

reboot_to_gdm
sleep 20
kbd_rec_start; mark "D: GDM greeter, session closed"
AUTOLOGIN=N web_session pr 193 15
sleep 5; shot 190f-gdm-then-closed; rd_keys
mark "D: manual login"
mon "sendkey esc"; sleep 2; mon "sendkey ret"; sleep 3
typestr $OSPW; mon "sendkey ret"; sleep 45
vm_state; shot 190g-desktop
collect_logs 190
