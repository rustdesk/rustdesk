set -x
source $HOME/w/src/lib/common.sh
cd $W
google-chrome --version; node --version; yarn --version
# rustdesk at the ref rustdesk-web-js's own tests use, for the protos; each web-js tree goes in its flutter/web.
git init -q rd && git -C rd fetch -q --depth 1 https://github.com/rustdesk/rustdesk.git e1786ef6375415d7c9dec7092aef0503c4426eaa \
  && git -C rd checkout -q FETCH_HEAD && git -C rd submodule update --init --depth 1 libs/hbb_common || exit 1
build_web() { # $1 = variant, $2 = ref to fetch, $3 = expected commit
  git init -q $W/wj-$1 && git -C $W/wj-$1 fetch -q --depth 1 https://github.com/rustdesk/rustdesk-web-js.git "$2" \
    && git -C $W/wj-$1 checkout -q FETCH_HEAD
  test "$(git -C $W/wj-$1 rev-parse HEAD)" = "$3" || { echo "web-js $1 is not $3"; return 1; }
  rm -rf $W/rd/flutter/web && mkdir -p $W/rd/flutter/web && cp -r $W/wj-$1/. $W/rd/flutter/web/ && rm -rf $W/rd/flutter/web/.git
  (cd $W/rd/flutter/web/js && yarn install --frozen-lockfile > $W/out/yarn-$1.log 2>&1 && yarn build >> $W/out/yarn-$1.log 2>&1)
  echo "build $1 exit=$?"; tail -4 $W/out/yarn-$1.log
  rm -rf $W/web-$1 && cp -r $W/rd/flutter/web $W/web-$1 && cp $W/src/drv/e2e.html $W/web-$1/
  ls $W/web-$1/js/dist
}
build_web pr refs/pull/110/head 375ae77013aabb0f4664e2e07ed8c2960391cdbe
build_web main refs/heads/main dcc6607d9a73d3364db271e51ed2251babc3452e
grep -c '"1.5.6"' $W/web-pr/js/dist/*.js
# The PR sends os_login to Linux peers from 1.5.6; the peer build reports 1.5.5. Lower that one constant in
# the PR bundle so it treats the peer as the 1.5.6 release.
python3 - $W/web-pr/js/dist <<'PY'
import sys, pathlib
hits = [(p, p.read_text().count('"1.5.6"')) for p in pathlib.Path(sys.argv[1]).glob("*.js")]
hits = [(p, n) for p, n in hits if n]
print("files with \"1.5.6\":", [(p.name, n) for p, n in hits])
assert len(hits) == 1 and hits[0][1] == 1
p = hits[0][0]; p.write_text(p.read_text().replace('"1.5.6"', '"1.5.5"'))
PY
(setsid nohup python3 -m http.server 8101 --bind 127.0.0.1 -d $W/web-pr > $W/http-pr.log 2>&1 < /dev/null &)
(setsid nohup python3 -m http.server 8102 --bind 127.0.0.1 -d $W/web-main > $W/http-main.log 2>&1 < /dev/null &)
mkdir -p $W/drv && cp $W/src/drv/drive.mjs $W/drv/ && cd $W/drv && npm init -y > /dev/null && npm install --no-audit --no-fund playwright-core@1.47.2 > npm.log 2>&1; echo npm=$?
sleep 2; curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8101/e2e.html http://127.0.0.1:8102/js/dist/index.js
