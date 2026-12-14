#!/bin/bash
# Double-clickable wrapper that runs run.sh inside Terminal.app.
#
# Add this file to System Settings > General > Login Items and macOS opens it
# in Terminal.app at login. That matters because Local Network permission is
# granted to the *responsible* app, per binary: under Terminal.app, ffmpeg
# inherits Terminal's grant. See "Surviving a reboot" in SETUP.md.
#
# The log contains timestamps and errors but not the camera password or
# stream key (see redact in lib.sh).

cd "$(dirname "$0")" || exit 1
source ./lib.sh

run_logged "$HOME/Library/Logs/brookcam.log" ./run.sh
