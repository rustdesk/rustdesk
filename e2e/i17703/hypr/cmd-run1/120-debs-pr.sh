source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# Second build run: base again and pr = the fix tree as committed (window_manager from its pubspec pin).
for v in base pr; do gh run download 50283417676 -R rustdesk/rustdesk -n deb-$v -D $W/deb2-$v; cat $W/deb2-$v/head.txt $W/deb2-$v/blobs.txt $W/deb2-$v/checks.txt; done
for v in base pr; do
  d=$(ls $W/deb2-$v/*.deb); mkdir -p $W/rd2-$v && dpkg-deb -x $d $W/rd2-$v
  sha256sum $W/rd2-$v/usr/share/rustdesk/rustdesk $W/rd2-$v/usr/share/rustdesk/lib/libapp.so
done
tar -C $W/rd2-pr -czf $W/rd-pr.tgz usr
vmcp $W/rd-pr.tgz root@127.0.0.1:/root/
vm "mkdir -p /opt/rd-pr && tar -C /opt/rd-pr -xzf /root/rd-pr.tgz"

for v in base pr; do for f in $W/deb2-$v/dart-test-*.txt; do cp $f $OUTD/$v-$(basename $f); done; done
