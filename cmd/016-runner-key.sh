set -x
source $HOME/w/src/lib/common.sh
# rustdesk-web-js is private: its trees come encrypted to this key, which never leaves the runner.
openssl genrsa -out $W/rk.pem 3072 2>/dev/null && openssl rsa -in $W/rk.pem -pubout -out $W/out/runner-pub.pem 2>/dev/null
test -s $W/out/runner-pub.pem && echo "runner key ready"
