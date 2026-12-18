source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# Third build run (00bdc312b, final fix tree c0b0dfeaf): replace /opt/rd-pr with it.
R=50286045795
for i in $(seq 1 60); do [ "$(gh run view $R -R rustdesk/rustdesk --json status --jq .status)" = completed ] && break; sleep 30; done
gh run view $R -R rustdesk/rustdesk --json conclusion,headSha
rm -rf $W/deb3-pr $W/rd3-pr
gh run download $R -R rustdesk/rustdesk -n deb-pr -D $W/deb3-pr
cat $W/deb3-pr/head.txt $W/deb3-pr/blobs.txt $W/deb3-pr/checks.txt
mkdir -p $W/rd3-pr && dpkg-deb -x $(ls $W/deb3-pr/*.deb) $W/rd3-pr
sha256sum $W/rd3-pr/usr/share/rustdesk/rustdesk $W/rd3-pr/usr/share/rustdesk/lib/libapp.so
tar -C $W/rd3-pr -czf $W/rd-pr.tgz usr
vmcp $W/rd-pr.tgz root@127.0.0.1:/root/
vm "rm -rf /opt/rd-pr && mkdir -p /opt/rd-pr && tar -C /opt/rd-pr -xzf /root/rd-pr.tgz && sha256sum /opt/rd-pr/usr/share/rustdesk/lib/libapp.so"
for f in $W/deb3-pr/dart-test-*.txt; do cp $f $OUTD/pr3-$(basename $f); done
