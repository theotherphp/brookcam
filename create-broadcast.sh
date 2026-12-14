#!/bin/bash
# Create a fresh YouTube broadcast for today with autoStart enabled.
# Called by run.sh once per day before starting ffmpeg.
#
# Requires in brookcam.env:
#   YOUTUBE_CLIENT_ID, YOUTUBE_CLIENT_SECRET, YOUTUBE_REFRESH_TOKEN
#   YOUTUBE_STREAM_KEY (used to identify the persistent stream)
#   YOUTUBE_BROADCAST_PRIVACY (optional, default: public)
#
# Prerequisites: brew install jq

set -euo pipefail

echots() { echo "$*" | ts '[%Y-%m-%d %H:%M:%S %Z]'; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ENV_PATH=~/brookcam/brookcam.env
if [[ ! -f "$ENV_PATH" ]]; then
  echots "env file not found: $ENV_PATH"
  exit 1
fi
source "$ENV_PATH"

API_BASE="https://www.googleapis.com/youtube/v3"
TODAY=$(date +"%a %b %-d, %Y")           # e.g. "Wed Mar 4, 2026"
BROADCAST_TITLE="Brookcam - $TODAY"
PRIVACY="${YOUTUBE_BROADCAST_PRIVACY:-public}"

# --- Refresh access token ---

echots "Refreshing access token..."

TOKEN_RESPONSE=$(curl -s -X POST "https://oauth2.googleapis.com/token" \
  -d "client_id=$YOUTUBE_CLIENT_ID" \
  -d "client_secret=$YOUTUBE_CLIENT_SECRET" \
  -d "refresh_token=$YOUTUBE_REFRESH_TOKEN" \
  -d "grant_type=refresh_token")

ACCESS_TOKEN=$(echo "$TOKEN_RESPONSE" | jq -r '.access_token // empty')

if [[ -z "$ACCESS_TOKEN" ]]; then
  echots "Error: Failed to refresh access token."
  echots "Response: $TOKEN_RESPONSE"
  exit 1
fi

auth_header="Authorization: Bearer $ACCESS_TOKEN"

# --- Check for existing broadcast today ---

echots "Checking for existing broadcast: $BROADCAST_TITLE"

# If any broadcast is already active on this channel, reconnecting ffmpeg to
# the same stream key is sufficient — creating a new broadcast would compete
# with the existing live video and cause "video unavailable" for viewers.
EXISTING=$(curl -s -G "$API_BASE/liveBroadcasts" \
  -H "$auth_header" \
  --data-urlencode "part=snippet" \
  --data-urlencode "broadcastStatus=active" \
  --data-urlencode "maxResults=50")

ACTIVE_ID=$(echo "$EXISTING" | jq -r '.items[0].id // empty')
ACTIVE_TITLE=$(echo "$EXISTING" | jq -r '.items[0].snippet.title // empty')

if [[ -n "$ACTIVE_ID" ]]; then
  echots "Broadcast already active: $ACTIVE_ID ($ACTIVE_TITLE), skipping creation."
  exit 0
fi

# If stuck in upcoming, delete it so we can create a fresh one
EXISTING=$(curl -s -G "$API_BASE/liveBroadcasts" \
  -H "$auth_header" \
  --data-urlencode "part=snippet" \
  --data-urlencode "broadcastStatus=upcoming" \
  --data-urlencode "maxResults=50")

MATCH=$(echo "$EXISTING" | jq -r \
  --arg title "$BROADCAST_TITLE" \
  '.items[]? | select(.snippet.title == $title) | .id' | head -1)

if [[ -n "$MATCH" ]]; then
  echots "Broadcast stuck in upcoming ($MATCH), deleting and recreating..."
  curl -s -X DELETE "$API_BASE/liveBroadcasts?id=$MATCH" \
    -H "$auth_header" > /dev/null
fi

# --- Get the persistent stream ID ---

echots "Looking up stream..."

STREAMS_RESPONSE=$(curl -s -G "$API_BASE/liveStreams" \
  -H "$auth_header" \
  --data-urlencode "part=id,snippet,cdn" \
  --data-urlencode "mine=true" \
  --data-urlencode "maxResults=50")

# Find the stream — prefer matching by stream key, fall back to first stream
STREAM_ID=$(echo "$STREAMS_RESPONSE" | jq -r \
  --arg key "$YOUTUBE_STREAM_KEY" \
  '[.items[]? | select(.cdn.ingestionInfo.streamName == $key)] | .[0].id // empty')

if [[ -z "$STREAM_ID" ]]; then
  # Fall back to first available stream
  STREAM_ID=$(echo "$STREAMS_RESPONSE" | jq -r '.items[0].id // empty')
fi

if [[ -z "$STREAM_ID" ]]; then
  echots "Error: No live streams found on this channel."
  echots "Create a stream in YouTube Studio first, or check your credentials."
  exit 1
fi

echots "Using stream: $STREAM_ID"

# --- Create broadcast ---

# Schedule start a few minutes from now (YouTube requires a future time)
SCHEDULED_START=$(date -u -v+2M +"%Y-%m-%dT%H:%M:%SZ")

echots "Creating broadcast: $BROADCAST_TITLE"

BROADCAST_RESPONSE=$(curl -s -X POST "$API_BASE/liveBroadcasts?part=snippet,contentDetails,status" \
  -H "$auth_header" \
  -H "Content-Type: application/json" \
  -d "$(cat <<EOF
{
  "snippet": {
    "title": "$BROADCAST_TITLE",
    "scheduledStartTime": "$SCHEDULED_START"
  },
  "contentDetails": {
    "enableAutoStart": true,
    "enableAutoStop": true,
    "enableDvr": false
  },
  "status": {
    "privacyStatus": "$PRIVACY",
    "selfDeclaredMadeForKids": false,
    "embeddable": true
  }
}
EOF
)")

BROADCAST_ID=$(echo "$BROADCAST_RESPONSE" | jq -r '.id // empty')

if [[ -z "$BROADCAST_ID" ]]; then
  echots "Error: Failed to create broadcast."
  echots "Response: $BROADCAST_RESPONSE"
  exit 1
fi

echots "Created broadcast: $BROADCAST_ID"

# --- Bind broadcast to stream ---

echots "Binding broadcast to stream..."

BIND_RESPONSE=$(curl -s -X POST \
  "$API_BASE/liveBroadcasts/bind?id=$BROADCAST_ID&part=id,contentDetails&streamId=$STREAM_ID" \
  -H "$auth_header" \
  -H "Content-Type: application/json")

BIND_ID=$(echo "$BIND_RESPONSE" | jq -r '.id // empty')

if [[ -z "$BIND_ID" ]]; then
  echots "Error: Failed to bind broadcast to stream."
  echots "Response: $BIND_RESPONSE"
  exit 1
fi

echots "Broadcast $BROADCAST_ID bound to stream $STREAM_ID"

# --- Allow embedding ---

# liveBroadcasts has no embeddable field (status.embeddable above is silently
# ignored), so new broadcasts inherit whatever YouTube's default is. Embedding
# is a property of the underlying video (same ID as the broadcast), so set it
# via videos.update. videos.update replaces the whole status part, so read the
# current status first and change only embeddable.

echots "Enabling embedding..."

VIDEO_STATUS=$(curl -s -G "$API_BASE/videos" \
  -H "$auth_header" \
  --data-urlencode "part=status" \
  --data-urlencode "id=$BROADCAST_ID" | jq -c '.items[0].status // empty')

if [[ -z "$VIDEO_STATUS" ]]; then
  echots "WARNING: Could not read video status; embedding may be disabled."
else
  EMBED_BODY=$(jq -n --arg id "$BROADCAST_ID" --argjson status "$VIDEO_STATUS" \
    '{id: $id, status: ($status | .embeddable = true
      | {privacyStatus, embeddable, license, publicStatsViewable,
         selfDeclaredMadeForKids: (.selfDeclaredMadeForKids // false)}
      | with_entries(select(.value != null)))}')
  EMBEDDABLE=$(curl -s -X PUT "$API_BASE/videos?part=status" \
    -H "$auth_header" \
    -H "Content-Type: application/json" \
    -d "$EMBED_BODY" | jq -r '.status.embeddable // empty')
  if [[ "$EMBEDDABLE" == "true" ]]; then
    echots "Embedding enabled."
  else
    echots "WARNING: Failed to enable embedding; check YouTube Studio."
  fi
fi
echots "Title: $BROADCAST_TITLE"
echots "Privacy: $PRIVACY"
echots "AutoStart: enabled — YouTube will go live when it detects RTMP input."
