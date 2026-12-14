#!/bin/bash
# Turn on embedding for a broadcast, at both levels YouTube keeps it:
#   - liveBroadcast contentDetails.enableEmbed
#   - video status.embeddable
# and print the before/after values (and any API error) for each.
#
# Usage: ./set-embed.sh [broadcast_id]   (default: the currently active one)

set -euo pipefail

ENV_PATH=~/brookcam/brookcam.env
source "$ENV_PATH"

API_BASE="https://www.googleapis.com/youtube/v3"

ACCESS_TOKEN=$(curl -s -X POST "https://oauth2.googleapis.com/token" \
  -d "client_id=$YOUTUBE_CLIENT_ID" \
  -d "client_secret=$YOUTUBE_CLIENT_SECRET" \
  -d "refresh_token=$YOUTUBE_REFRESH_TOKEN" \
  -d "grant_type=refresh_token" | jq -r '.access_token // empty')
[[ -n "$ACCESS_TOKEN" ]] || { echo "token refresh failed"; exit 1; }
auth_header="Authorization: Bearer $ACCESS_TOKEN"

if [[ -n "${1:-}" ]]; then
  BROADCAST=$(curl -s -G "$API_BASE/liveBroadcasts" -H "$auth_header" \
    --data-urlencode "part=id,status,contentDetails" --data-urlencode "id=$1")
else
  BROADCAST=$(curl -s -G "$API_BASE/liveBroadcasts" -H "$auth_header" \
    --data-urlencode "part=id,status,contentDetails" \
    --data-urlencode "broadcastStatus=active")
fi
ID=$(echo "$BROADCAST" | jq -r '.items[0].id // empty')
[[ -n "$ID" ]] || { echo "no broadcast found"; echo "$BROADCAST"; exit 1; }

show() {
  local b v
  b=$(curl -s -G "$API_BASE/liveBroadcasts" -H "$auth_header" \
    --data-urlencode "part=status,contentDetails" --data-urlencode "id=$ID" |
    jq -r '.items[0] | "\(.status.lifeCycleStatus) enableEmbed=\(.contentDetails.enableEmbed)"')
  v=$(curl -s -G "$API_BASE/videos" -H "$auth_header" \
    --data-urlencode "part=status" --data-urlencode "id=$ID" |
    jq -r '.items[0].status.embeddable')
  echo "  $ID: $b, video embeddable=$v"
}

echo "Before:"; show

# liveBroadcasts.update replaces all of contentDetails, so send back the
# current values with only enableEmbed changed. Drop the read-only fields.
echo "Updating broadcast contentDetails.enableEmbed..."
BODY=$(echo "$BROADCAST" | jq -c '.items[0]
  | {id, contentDetails: (.contentDetails | .enableEmbed = true
      | del(.boundStreamId, .boundStreamLastUpdateTimeMs))}')
curl -s -X PUT "$API_BASE/liveBroadcasts?part=contentDetails" \
  -H "$auth_header" -H "Content-Type: application/json" -d "$BODY" |
  jq '{enableEmbed: .contentDetails.enableEmbed, error: .error}'

echo "Updating video status.embeddable..."
VSTATUS=$(curl -s -G "$API_BASE/videos" -H "$auth_header" \
  --data-urlencode "part=status" --data-urlencode "id=$ID" | jq -c '.items[0].status')
VBODY=$(jq -n --arg id "$ID" --argjson s "$VSTATUS" \
  '{id: $id, status: ($s | .embeddable = true
     | {privacyStatus, embeddable, license, publicStatsViewable,
        selfDeclaredMadeForKids: (.selfDeclaredMadeForKids // false)}
     | with_entries(select(.value != null)))}')
curl -s -X PUT "$API_BASE/videos?part=status" \
  -H "$auth_header" -H "Content-Type: application/json" -d "$VBODY" |
  jq '{embeddable: .status.embeddable, error: .error}'

echo "After:"; show
echo "Re-run ./check-embed.sh in a few minutes to see whether it sticks."
