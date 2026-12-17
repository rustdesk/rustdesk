set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
# Debug libs with flutter,linux-pkg-config,drm,drm-wake: base 2b9ff2a81, pr c5b17523d (run 50022673408).
until [ "$(gh run view 50022673408 -R rustdesk/rustdesk --json status --jq .status)" = completed ]; do sleep 30; done
gh run view 50022673408 -R rustdesk/rustdesk --json conclusion --jq .conclusion
for v in base pr; do rm -rf $W/drm-$v; gh run download 50022673408 -R rustdesk/rustdesk -n linux-drm-lib-$v -D $W/drm-$v; sha256sum $W/drm-$v/*; vmcp $W/drm-$v/liblibrustdesk.so root@127.0.0.1:/root/drm-$v.so; done
