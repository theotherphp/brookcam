#!/bin/bash
# Double-clickable wrapper that runs watchdog.sh inside Terminal.app.
# Add it to Login Items alongside run.command (see SETUP.md).
#
# No network wait is needed here: the watchdog sleeps 5 minutes before its
# first check.

cd "$(dirname "$0")" || exit 1
source ./lib.sh

run_logged "$HOME/Library/Logs/brookcam-watchdog.log" ./watchdog.sh
