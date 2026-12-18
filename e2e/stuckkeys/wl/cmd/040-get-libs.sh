set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
cd $W
# Debug libraries (flutter,linux-pkg-config,drm,drm-wake) built by e2e-stuckkeys-linux-drm.yml on this branch.
RUN=$(gh run list -R rustdesk/rustdesk --branch e2e/stuckkeys3 --workflow e2e-stuckkeys-linux-drm.yml --limit 1 --json databaseId --jq '.[0].databaseId')
echo "build run $RUN"
until [ "$(gh run view $RUN -R rustdesk/rustdesk --json status --jq .status)" = completed ]; do sleep 30; done
gh run view $RUN -R rustdesk/rustdesk --json conclusion,jobs --jq '.conclusion, (.jobs[] | "\(.name) \(.conclusion)")'
for v in base pr; do rm -rf $W/drm-$v; gh run download $RUN -R rustdesk/rustdesk -n linux-drm-lib-$v -D $W/drm-$v; sha256sum $W/drm-$v/*; vmcp $W/drm-$v/liblibrustdesk.so root@127.0.0.1:/root/drm-$v.so; done
