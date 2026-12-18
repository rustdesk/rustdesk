source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# Fourth build run (4b35dc63a, final fix tree c0573cc48): replace /opt/rd-pr with it.
R=50288077742
for i in $(seq 1 60); do [ "$(gh run view $R -R rustdesk/rustdesk --json status --jq .status)" = completed ] && break; sleep 30; done
gh run view $R -R rustdesk/rustdesk --json conclusion,headSha
rm -rf $W/deb4-pr $W/rd4-pr
gh run download $R -R rustdesk/rustdesk -n deb-pr -D $W/deb4-pr
cat $W/deb4-pr/head.txt $W/deb4-pr/blobs.txt $W/deb4-pr/checks.txt
mkdir -p $W/rd4-pr && dpkg-deb -x $(ls $W/deb4-pr/*.deb) $W/rd4-pr
sha256sum $W/rd4-pr/usr/share/rustdesk/rustdesk $W/rd4-pr/usr/share/rustdesk/lib/libapp.so
tar -C $W/rd4-pr -czf $W/rd-pr.tgz usr
vmcp $W/rd-pr.tgz root@127.0.0.1:/root/
vm "rm -rf /opt/rd-pr && mkdir -p /opt/rd-pr && tar -C /opt/rd-pr -xzf /root/rd-pr.tgz && sha256sum /opt/rd-pr/usr/share/rustdesk/lib/libapp.so"
for f in $W/deb4-pr/dart-test-*.txt; do cp $f $OUTD/pr4-$(basename $f); done
