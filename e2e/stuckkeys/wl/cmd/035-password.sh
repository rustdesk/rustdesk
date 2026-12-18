set -x
source $HOME/w/src/e2e/stuckkeys/wl/common.sh
# The password set in 030 can be lost when the service is not listening yet: set it again once it listens.
vm 'for i in $(seq 1 120); do ss -ltn | grep -q 21118 && break; sleep 2; done; ss -ltn | grep 21118'
vm "rustdesk --password $RDPW; echo rc=\$?"
sleep 3
vm 'systemctl restart rustdesk; for i in $(seq 1 120); do ss -ltn | grep -q 21118 && break; sleep 2; done; systemctl is-active rustdesk; ss -ltn | grep 21118'
sleep 5
rd_procs
