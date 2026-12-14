#!/bin/bash
# Usage: ./run.sh         Start brookcam (Ctrl-C to stop)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echots() { echo "$*" | ts '[%Y-%m-%d %H:%M:%S %Z]'; }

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
