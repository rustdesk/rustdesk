set -x
source $HOME/w/src/e2e/pr17723/common.sh
vm 'DEBIAN_FRONTEND=noninteractive apt-get install -yq --reinstall /root/pr.deb > /tmp/apt-pr.log 2>&1 || dpkg -i /root/pr.deb >> /tmp/apt-pr.log 2>&1; echo rc=$?; tail -2 /tmp/apt-pr.log'
wait_listen
vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so; grep -c "drm-cache-refresh" /usr/share/rustdesk/lib/librustdesk.so; grep -E "direct-server|drm" /root/.config/rustdesk/RustDesk2.toml'
echo "RESULT pr lib: $(vm 'sha256sum /usr/share/rustdesk/lib/librustdesk.so | cut -c1-16')"
