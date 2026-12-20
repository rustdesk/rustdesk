source $HOME/w/src/e2e/smoke/wl/common.sh
python3 -I $SRC/e2e/smoke/verdict.py $W/out | tee $W/out/results.md
echo "verdict exit=${PIPESTATUS[0]}"
