set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
vm 'systemctl stop rustdesk; cp /root/drm-base.so /usr/share/rustdesk/lib/librustdesk.so; sha256sum /usr/share/rustdesk/lib/librustdesk.so'
# The debug librustdesk.so was built on ubuntu-24.04 against its shared libvpx/libyuv/libaom/libopus;
# Ubuntu 26.04 ships other sonames. Copy the missing ones from this runner into the VM.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq libvpx9 libyuv0 libaom3 libopus0 > $W/apt-libs.log 2>&1; echo apt=$?
vm 'mkdir -p /usr/local/lib/rdcompat; echo /usr/local/lib/rdcompat > /etc/ld.so.conf.d/rdcompat.conf'
for round in 1 2 3 4 5; do
  missing=$(vm 'ldd /usr/share/rustdesk/lib/librustdesk.so | awk "/not found/{print \$1}"')
  echo "round $round missing: $missing"
  [ -z "$missing" ] && break
  for so in $missing; do
    p=$(ldconfig -p | awk -v s="$so" '$1==s && /x86-64/{print $NF; exit}')
    if [ -n "$p" ]; then vmcp "$(readlink -f $p)" root@127.0.0.1:/usr/local/lib/rdcompat/$so; else echo "not on host: $so"; fi
  done
  vm ldconfig
done
vm 'ldd /usr/share/rustdesk/lib/librustdesk.so | grep -c "not found"; ls /usr/local/lib/rdcompat'
vm 'systemctl start rustdesk; sleep 15; systemctl is-active rustdesk; ss -ltn | grep 21118'
rd_procs
vm 'for f in /sys/class/input/event*/device/name; do echo "$f: $(cat $f)"; done'
