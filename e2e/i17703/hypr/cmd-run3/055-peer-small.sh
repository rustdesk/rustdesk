source $HOME/w/src/e2e/i17703/hypr/lib.sh
source $F/tests.sh
source $F/tests3.sh
cd $W
# Smaller peer screen (1024x640), so an adjusted frame fits on every desktop here (openbox on Xvfb
# maximizes to 1280x1024).
docker rm -f peer
docker run -d --name peer --network host -e PEER_RES=1024x640 -v /opt/rd:/opt/rd:ro -v $E:/e2e:ro \
  -v $W/peer-out:/e2e-out:ro -v $W/peer-secret:/e2e-secret:ro ubuntu:24.04 bash /e2e/peer.sh
sleep 5
for i in $(seq 1 240); do ss -ltn | grep -q ':21118 ' && break; sleep 1; done
ss -ltn | grep ':21118 ' || docker logs peer | tail -20
docker exec peer bash -c 'DISPLAY=:99 xdpyinfo 2>/dev/null | grep dimensions' || true
vm 'timeout 5 bash -c "</dev/tcp/10.0.2.2/21118" && echo "peer reachable from the VM"'
