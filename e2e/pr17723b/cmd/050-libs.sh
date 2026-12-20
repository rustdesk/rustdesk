set -x
source $HOME/w/src/e2e/pr17723b/common.sh
cd $W
# Release (no LTO) libraries of base e52d5a3c7 and PR 9e00b8b23, both with the "Displays changed"
# count log, built by e2e-pr17723b-build.yml on this branch.
RUN=$(gh run list -R rustdesk/rustdesk --branch e2e/pr17723b --workflow e2e-pr17723b-build.yml --limit 1 --json databaseId --jq '.[0].databaseId')
echo "build run $RUN"
until [ "$(gh run view $RUN -R rustdesk/rustdesk --json status --jq .status)" = completed ]; do sleep 30; done
gh run view $RUN -R rustdesk/rustdesk --json conclusion,jobs --jq '.conclusion, (.jobs[] | "\(.name) \(.conclusion)")'
for v in base pr; do
  rm -rf $W/drm-$v; gh run download $RUN -R rustdesk/rustdesk -n linux-drm-lib-$v -D $W/drm-$v
  echo "RESULT lib $v: $(sha256sum $W/drm-$v/liblibrustdesk.so | cut -c1-16) count_log=$(grep -c 'e2e: ' $W/drm-$v/liblibrustdesk.so)"
  vmcp $W/drm-$v/liblibrustdesk.so root@127.0.0.1:/root/drm-$v.so
done
vm 'systemctl stop rustdesk; cp /root/drm-base.so /usr/share/rustdesk/lib/librustdesk.so'
# Built on ubuntu-24.04 against its shared libvpx/libyuv/libaom/libopus; 26.04 ships other sonames.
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
echo "RESULT libs: missing_after=$(vm 'ldd /usr/share/rustdesk/lib/librustdesk.so | grep -c "not found"')"
vm 'systemctl start rustdesk'
wait_listen
rd_procs
