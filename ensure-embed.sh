#!/bin/bash
# Make sure the live broadcast's video allows embedding.
#
# Started in the background by run.sh just before ffmpeg, and safe to run by
# hand. Waits for the broadcast to go live, then sets the video's
# status.embeddable and keeps checking until it has stayed true for a minute.
#
# Why after go-live: YouTube resets embeddable to the channel default when a
# broadcast transitions to live, so setting it at creation time does not stick
# (Dec 2026: the default became false). liveBroadcast contentDetails.enableEmbed
# cannot be written (invalidEmbedSetting); it mirrors the video's flag.

set -euo pipefail

source "$(dirname "$0")/lib.sh"
LOG_TAG="embed: "
load_env

POLL=15            # seconds between checks
TIMEOUT=900        # give up if not live after this long
STABLE_NEEDED=4    # consecutive "true while live" checks before exiting

yt_auth || exit 1

# Prints the ID of the broadcast that is actually live, or nothing.
live_id() {
  yt_get liveBroadcasts part=id,status broadcastStatus=active |
    jq -r '[.items[]? | select(.status.lifeCycleStatus == "live")][0].id // empty'
}

video_status() {
  yt_get videos part=status id="$1" | jq -c '.items[0].status // empty'
}

# videos.update replaces the whole status part, so send back the current
# values with only embeddable changed.
set_embeddable() {
  local id="$1" status="$2" body
  body=$(jq -n --arg id "$id" --argjson s "$status" \
    '{id: $id, status: ($s | .embeddable = true
       | {privacyStatus, embeddable, license, publicStatsViewable,
          selfDeclaredMadeForKids: (.selfDeclaredMadeForKids // false)}
       | with_entries(select(.value != null)))}')
  yt_send PUT "videos?part=status" "$body" |
    jq -r '.status.embeddable // (.error.message // "unknown error")'
}

start=$(date +%s)
stable=0
announced=""

while (( $(date +%s) - start < TIMEOUT )); do
  id=$(live_id || true)
  if [[ -z "$id" ]]; then
    stable=0
    sleep "$POLL"
    continue
  fi
  if [[ "$id" != "$announced" ]]; then
    echots "broadcast $id is live, checking embedding"
    announced="$id"
  fi

  status=$(video_status "$id" || true)
  if [[ -z "$status" ]]; then
    echots "WARNING: could not read status of $id"
  elif [[ "$(echo "$status" | jq -r '.embeddable')" == "true" ]]; then
    stable=$(( stable + 1 ))
    if (( stable >= STABLE_NEEDED )); then
      echots "embedding confirmed on $id"
      exit 0
    fi
  else
    stable=0
    echots "embedding is off on $id, turning it on: $(set_embeddable "$id" "$status")"
  fi
  sleep "$POLL"
done

echots "WARNING: gave up after ${TIMEOUT}s; embedding not confirmed"
exit 1
