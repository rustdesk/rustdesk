set -x
source $HOME/w/src/e2e/pr17723b/common.sh
# 030 copied only poll.py and ld.py: the 060/070 rounds ran without the HPD hold.
vmcp $E/hp.py root@127.0.0.1:/root/e2e/
vm "ls -l /root/e2e/"
