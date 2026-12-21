#!/bin/bash
# Private podman root for the fixlinux group (r17407 follow-ups), so one rm -rf removes everything.
D=$HOME/fixlinux-e2e
export XDG_RUNTIME_DIR=$D/containers/xdg-run XDG_CONFIG_HOME=$D/containers/xdg-config XDG_DATA_HOME=$D/containers/xdg-data
mkdir -p "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME"
chmod 700 "$XDG_RUNTIME_DIR"
exec podman --root "$D/containers/storage" --runroot "$D/containers/run" --tmpdir "$D/containers/tmp" \
  --cgroup-manager=cgroupfs --events-backend=file "$@"
