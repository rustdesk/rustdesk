#!/bin/bash
D=$HOME/rd-r17407-shot
export XDG_RUNTIME_DIR=$D/containers/xdg-run XDG_CONFIG_HOME=$D/containers/xdg-config XDG_DATA_HOME=$D/containers/xdg-data
mkdir -p $XDG_RUNTIME_DIR $XDG_CONFIG_HOME $XDG_DATA_HOME
exec podman --root $D/containers/storage --runroot $D/containers/runroot --tmpdir $D/containers/tmp --cgroup-manager=cgroupfs "$@"
