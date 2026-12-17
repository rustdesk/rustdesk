#!/bin/sh
# sway runs this for Mod4+w: one line per binding that fired.
echo "$(date +%s.%N) super+w" >> "$E2E_OUT/binds.log"
