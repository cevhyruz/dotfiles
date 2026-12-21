#!/usr/bin/env bash

pkill waybar
while pgrep -x waybar >/dev/null; do sleep 0.1; done
waybar &
