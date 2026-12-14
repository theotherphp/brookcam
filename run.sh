#!/bin/bash
# Usage: ./run.sh         Start brookcam (Ctrl-C to stop)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echots() { echo "$*" | ts '[%Y-%m-%d %H:%M:%S %Z]'; }

# Only one run.sh at a time. Two copies (e.g. a second run.command started
# by hand, or a Terminal window restored at login alongside the Login Item)
# fight over the camera and stream key, and create competing broadcasts.
# mkdir is atomic, so it works as a lock without flock (which macOS lacks). A lock left behind by a
# run.sh that died without cleaning up is detected by its PID and replaced.
LOCK=/tmp/brookcam-run.lock
acquire_lock() {
  mkdir "$LOCK" 2> /dev/null && echo $$ > "$LOCK/pid"
}
if ! acquire_lock; then
  other=$(cat "$LOCK/pid" 2> /dev/null || true)
  if [[ -n "$other" ]] && ps -p "$other" -o command= 2> /dev/null | grep -q 'run\.sh'; then
    echots "ERROR: run.sh is already running (pid $other), exiting."
    echots "Run ./status.sh to see how the other copy was started."
    exit 1
  fi
  echots "Removing stale lock from pid ${other:-unknown}"
  rm -rf "$LOCK"
  if ! acquire_lock; then
    echots "ERROR: could not take lock $LOCK, exiting."
    exit 1
  fi
fi
trap 'rm -rf "$LOCK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

source ~/brookcam/brookcam.env   # for CAMERA_IP

# Wait until both YouTube and the camera answer, several checks in a row.
# After a reboot the network can come up and then drop again for a moment
# while the interfaces settle, so a single success is not enough: on
# Dec 14 one googleapis check passed and the token refresh and camera
# connection both failed a second later. nc is used for the camera because
# it is Apple-signed and so has Local Network access from Terminal (see
# check-camera.sh). Gives up after ~3 minutes and tries anyway.
wait_for_network() {
  local ok=0 waited=0
  while (( ok < 3 )); do
    if curl -s -o /dev/null -m 3 https://www.googleapis.com/generate_204 &&
       nc -z -G 3 -w 3 "$CAMERA_IP" 554 2> /dev/null; then
      ok=$(( ok + 1 ))
    else
      ok=0
      (( waited == 0 )) && echots "waiting for network and camera..."
    fi
    (( ok < 3 )) || break
    sleep 2
    waited=$(( waited + 2 ))
    if (( waited >= 180 )); then
      echots "WARNING: network/camera still not reachable after ${waited}s, trying anyway"
      return
    fi
  done
  (( waited > 4 )) && echots "network and camera up after ${waited}s"
  return 0
}

while true; do
  wait_for_network

  echots "Creating broadcast..."
  if bash "$SCRIPT_DIR/create-broadcast.sh"; then
    echots "Broadcast ready, waiting 5s for YouTube to process..."
    sleep 5
  else
    echots "WARNING: Broadcast creation failed, continuing anyway"
  fi

  # Delete finished broadcasts older than a week (they stay public otherwise).
  bash "$SCRIPT_DIR/cleanup-broadcasts.sh" || echots "WARNING: broadcast cleanup failed"

  # Embedding can only be set once the broadcast is live, i.e. after ffmpeg
  # has been sending for a while, so do it in the background.
  bash "$SCRIPT_DIR/ensure-embed.sh" &
  embed_pid=$!

  start=$(date +%s)
  bash "$SCRIPT_DIR/brookcam.sh"
  elapsed=$(( $(date +%s) - start ))

  kill "$embed_pid" 2> /dev/null || true

  if [[ $elapsed -lt 30 ]]; then
    echots "Stream exited after ${elapsed}s (network or camera issue?), retrying in 5m..."
    sleep 300
  else
    echots "Stream exited after ${elapsed}s, restarting in 30s..."
    sleep 30
  fi
done
