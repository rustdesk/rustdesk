set -x
source $HOME/w/src/e2e/i17703/hypr/lib.sh
cd $W
# base (15624fb6f Dart) and pr (c70b2f364) from this harness's build run, both over master 7e4f03952's librustdesk.so.
R=
for i in $(seq 1 60); do
  R=$(gh run list -R rustdesk/rustdesk --workflow e2e-i17703-build.yml --branch e2e/pr17714-edge-build --limit 1 --json databaseId --jq '.[0].databaseId')
  [ -n "$R" ] && [ "$(gh run view $R -R rustdesk/rustdesk --json status --jq .status)" = completed ] && break
  sleep 30
done
echo "build run $R"
gh run view $R -R rustdesk/rustdesk --json conclusion,headSha
for v in base pr; do
  gh run download $R -R rustdesk/rustdesk -n deb-$v -D $W/deb-$v; cat $W/deb-$v/head.txt $W/deb-$v/blobs.txt $W/deb-$v/checks.txt
  d=$(ls $W/deb-$v/*.deb); mkdir -p $W/rd-$v && dpkg-deb -x $d $W/rd-$v
  sha256sum $W/rd-$v/usr/share/rustdesk/rustdesk $W/rd-$v/usr/share/rustdesk/lib/libapp.so $W/rd-$v/usr/share/rustdesk/lib/librustdesk.so
  tar -C $W/rd-$v -czf $W/rd-$v.tgz usr
  vmcp $W/rd-$v.tgz root@127.0.0.1:/root/
  vm "mkdir -p /opt/rd-$v && tar -C /opt/rd-$v -xzf /root/rd-$v.tgz"
done
vm 'ldd /opt/rd-pr/usr/share/rustdesk/lib/librustdesk.so /opt/rd-pr/usr/share/rustdesk/rustdesk | grep "not found" || echo "all libs found"'
vm 'install -d -o alice -g alice -m 700 /tmp/e2e'
vmcp $F/files/e2e-launch root@127.0.0.1:/usr/local/bin/; vm chmod 755 /usr/local/bin/e2e-launch
vmcp $F/files/hyprland-float.lua root@127.0.0.1:/tmp/
vm "install -o alice -g alice -m 644 /tmp/hyprland-float.lua /home/alice/.config/hypr/hyprland.lua"
hy hyprctl reload; sleep 2
hy hyprctl getoption general:resize_on_border
hy hyprctl getoption general:border_size
hy hyprctl clients -j | jq -c '.[]|{class,title,pid,at,size,floating,fullscreen}'
