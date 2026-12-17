source $HOME/w/src/lib/common.sh
P=/usr/local/bin/privacy-probe
update_probe
vm 'pkill -f "[p]rivacy-probe"; pkill -f "[p]ortal-cast"; true'
vm 'loginctl unlock-sessions'; sleep 3
sess_bg inhib 'python3 -c "import dbus,time; b=dbus.SessionBus(); s=b.get_object(\"org.freedesktop.ScreenSaver\",\"/ScreenSaver\"); print(\"inhibit\", s.Inhibit(\"e2e\",\"test\",dbus_interface=\"org.freedesktop.ScreenSaver\"), flush=True); time.sleep(100000)"'
sleep 2; vm 'cat /tmp/inhib.log'
st() { echo "-- $1: $(shot kde-w-$1 | sed 's/.*mean=//')"; }
st 00-unlocked
for mode in start start runid runid start; do
  echo "### $mode"
  [ $mode = runid ] && E="KWIN_RUN_BY_ID=1 " || E=""
  sess_bg pt "$E$P kwin --secs 6"; sleep 9
  vm 'grep -E "script|ACK|BLACKOUT|RESTORE" /tmp/pt.log'
  vm 'journalctl -b --no-pager --since "-12s" -o short-precise | grep -E "rustdesk-privacy marked" | cut -c1-120'
done
