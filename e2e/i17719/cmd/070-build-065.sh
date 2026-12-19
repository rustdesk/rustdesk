set -x
source $HOME/w/src/e2e/i17719/common.sh
# libdrmtap 0.6.5 built by PR #17732's build.py (pin 7cb07f4), the same way the CI step does.
sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq meson ninja-build pkg-config libdrm-dev libegl1-mesa-dev libgles2-mesa-dev > $W/apt-meson.log 2>&1; echo apt=$?
rm -rf $W/pin && git init -q $W/pin && git -C $W/pin remote add origin https://github.com/rustdesk/rustdesk.git
git -C $W/pin fetch -q --depth 1 origin 34a9c551c18d53b837f3cf4a77bac07a80d768d6 && git -C $W/pin checkout -q FETCH_HEAD
cd $W/pin && python3 - <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("b", "build.py")
b = importlib.util.module_from_spec(spec)
sys.argv = ["build.py"]
spec.loader.exec_module(b)
print("BUILT", b.build_libdrmtap_so(), b.LIBDRMTAP_SHA_PINNED)
PY
so=$(ls $W/pin/third_party/libdrmtap/build-pkg/libdrmtap.so.0.6.* | head -1); ls -l $so; sha256sum $so
git -C $W/pin/third_party/libdrmtap log --oneline -1
vmcp $so root@127.0.0.1:/usr/lib/rustdesk/
vm "cd /usr/lib/rustdesk && cp -P libdrmtap.so.0 /root/libdrmtap.so.0.base-link && ln -sf $(basename $so) libdrmtap.so.0 && ls -l /usr/lib/rustdesk && systemctl restart rustdesk"
wait_listen
echo "RESULT swap: libdrmtap.so.0 -> $(vm 'readlink /usr/lib/rustdesk/libdrmtap.so.0') ($(git -C $W/pin/third_party/libdrmtap rev-parse --short HEAD))"
