#!/bin/bash
# Usage: ./run.sh         Start brookcam (Ctrl-C to stop)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echots() { echo "$*" | ts '[%Y-%m-%d %H:%M:%S %Z]'; }

# Only one run.sh at a time. Two copies (e.g. launchd agents and Login Items
# both active, or a second run.command started by hand) fight over the camera
# and stream key, and create competing broadcasts. mkdir is atomic, so it
# works as a lock without flock (which macOS lacks). A lock left behind by a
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

while true; do
  echots "Creating broadcast..."
  if bash "$SCRIPT_DIR/create-broadcast.sh"; then
    echots "Broadcast ready, waiting 5s for YouTube to process..."
    sleep 5
  else
    echots "WARNING: Broadcast creation failed, continuing anyway"
  fi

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
