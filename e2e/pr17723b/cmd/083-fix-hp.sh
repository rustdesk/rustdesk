set -x
source $HOME/w/src/e2e/pr17723b/common.sh
cd $W
RUN=$(gh run list -R rustdesk/rustdesk --branch e2e/pr17723b --workflow e2e-pr17723b-fix.yml --limit 1 --json databaseId --jq '.[0].databaseId')
echo "fix build run $RUN"
until [ "$(gh run view $RUN -R rustdesk/rustdesk --json status --jq .status)" = completed ]; do sleep 30; done
gh run view $RUN -R rustdesk/rustdesk --json conclusion,jobs --jq '.conclusion, (.jobs[] | "\(.name) \(.conclusion)")'
rm -rf $W/drm-fix; gh run download $RUN -R rustdesk/rustdesk -n linux-drm-lib-fix -D $W/drm-fix
echo "RESULT lib fix: $(sha256sum $W/drm-fix/liblibrustdesk.so | cut -c1-16) count_log=$(grep -c 'e2e: ' $W/drm-fix/liblibrustdesk.so)"
vmcp $W/drm-fix/liblibrustdesk.so root@127.0.0.1:/root/drm-fix.so
bash $E/race.sh fix 20 fix-hp
