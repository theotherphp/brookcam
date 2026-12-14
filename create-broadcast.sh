#!/bin/bash
# Create a fresh YouTube broadcast for today with autoStart enabled.
# Called by run.sh before each ffmpeg start.
#
# Requires in brookcam.env:
#   YOUTUBE_CLIENT_ID, YOUTUBE_CLIENT_SECRET, YOUTUBE_REFRESH_TOKEN
#   YOUTUBE_STREAM_KEY (used to identify the persistent stream)
#   YOUTUBE_BROADCAST_PRIVACY (optional, default: public)

set -euo pipefail

source "$(dirname "$0")/lib.sh"
load_env

TODAY=$(date +"%a %b %-d, %Y")           # e.g. "Wed Mar 4, 2026"
BROADCAST_TITLE="Brookcam - $TODAY"
PRIVACY="${YOUTUBE_BROADCAST_PRIVACY:-public}"

echots "Refreshing access token..."
yt_auth

# --- Check for existing broadcast today ---

echots "Checking for existing broadcast: $BROADCAST_TITLE"

# If any broadcast is already active on this channel, reconnecting ffmpeg to
# the same stream key is sufficient — creating a new broadcast would compete
# with the existing live video and cause "video unavailable" for viewers.
EXISTING=$(yt_get liveBroadcasts part=snippet broadcastStatus=active maxResults=50)

ACTIVE_ID=$(echo "$EXISTING" | jq -r '.items[0].id // empty')
ACTIVE_TITLE=$(echo "$EXISTING" | jq -r '.items[0].snippet.title // empty')

if [[ -n "$ACTIVE_ID" ]]; then
  echots "Broadcast already active: $ACTIVE_ID ($ACTIVE_TITLE), skipping creation."
  exit 0
fi

# If stuck in upcoming, delete it so we can create a fresh one
EXISTING=$(yt_get liveBroadcasts part=snippet broadcastStatus=upcoming maxResults=50)

MATCH=$(echo "$EXISTING" | jq -r \
  --arg title "$BROADCAST_TITLE" \
  '.items[]? | select(.snippet.title == $title) | .id' | head -1)

if [[ -n "$MATCH" ]]; then
  echots "Broadcast stuck in upcoming ($MATCH), deleting and recreating..."
  yt_send DELETE "liveBroadcasts?id=$MATCH" > /dev/null
fi

# --- Get the persistent stream ID ---

echots "Looking up stream..."

STREAMS_RESPONSE=$(yt_get liveStreams part=id,snippet,cdn mine=true maxResults=50)

# Find the stream — prefer matching by stream key, fall back to first stream
STREAM_ID=$(echo "$STREAMS_RESPONSE" | jq -r \
  --arg key "$YOUTUBE_STREAM_KEY" \
  '[.items[]? | select(.cdn.ingestionInfo.streamName == $key)] | .[0].id // empty')

if [[ -z "$STREAM_ID" ]]; then
  STREAM_ID=$(echo "$STREAMS_RESPONSE" | jq -r '.items[0].id // empty')
fi

if [[ -z "$STREAM_ID" ]]; then
  echots "Error: No live streams found on this channel."
  echots "Create a stream in YouTube Studio first, or check your credentials."
  exit 1
fi

echots "Using stream: $STREAM_ID"

# --- Create broadcast ---

# Schedule start a few minutes from now (YouTube requires a future time).
# Embedding is not set here: YouTube resets it when the broadcast goes live,
# so ensure-embed.sh sets it afterwards.
SCHEDULED_START=$(date -u -v+2M +"%Y-%m-%dT%H:%M:%SZ")

echots "Creating broadcast: $BROADCAST_TITLE"

BODY=$(jq -n --arg title "$BROADCAST_TITLE" --arg start "$SCHEDULED_START" \
  --arg privacy "$PRIVACY" '{
    snippet: {title: $title, scheduledStartTime: $start},
    contentDetails: {enableAutoStart: true, enableAutoStop: true, enableDvr: false},
    status: {privacyStatus: $privacy, selfDeclaredMadeForKids: false}
  }')
BROADCAST_RESPONSE=$(yt_send POST "liveBroadcasts?part=snippet,contentDetails,status" "$BODY")

BROADCAST_ID=$(echo "$BROADCAST_RESPONSE" | jq -r '.id // empty')

if [[ -z "$BROADCAST_ID" ]]; then
  echots "Error: Failed to create broadcast."
  echots "Response: $BROADCAST_RESPONSE"
  exit 1
fi

echots "Created broadcast: $BROADCAST_ID"

# --- Bind broadcast to stream ---

echots "Binding broadcast to stream..."

BIND_RESPONSE=$(yt_send POST \
  "liveBroadcasts/bind?id=$BROADCAST_ID&part=id,contentDetails&streamId=$STREAM_ID")

if [[ -z "$(echo "$BIND_RESPONSE" | jq -r '.id // empty')" ]]; then
  echots "Error: Failed to bind broadcast to stream."
  echots "Response: $BIND_RESPONSE"
  exit 1
fi

echots "Broadcast $BROADCAST_ID bound to stream $STREAM_ID"
echots "Title: $BROADCAST_TITLE"
echots "Privacy: $PRIVACY"
echots "AutoStart: enabled — YouTube will go live when it detects RTMP input."
