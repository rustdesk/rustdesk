#!/bin/bash
D=$HOME/rd-e2e-blur/containers
export XDG_RUNTIME_DIR=$D/run XDG_DATA_HOME=$D/data XDG_CONFIG_HOME=$D/config
mkdir -p $D/run $D/data $D/config $D/tmp && chmod 700 $D/run
exec podman --root $D/storage --runroot $D/runroot --tmpdir $D/tmp --cgroup-manager=cgroupfs "$@"
