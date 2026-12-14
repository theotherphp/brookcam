#!/bin/bash
# Delete completed Brookcam broadcasts (and their videos) that ended more than
# KEEP_DAYS ago. Finished broadcasts stay on the channel as public videos, so
# without this anyone can scroll back through old court footage. A week is
# kept so check-embed.sh still has some history to compare.
#
# Called by run.sh after create-broadcast.sh. Safe to run by hand:
#   ./cleanup-broadcasts.sh            delete
#   ./cleanup-broadcasts.sh --dry-run  only list what would be deleted
#
# Only broadcasts titled "Brookcam - ..." (the ones create-broadcast.sh makes)
# are touched; anything created by hand in YouTube Studio is left alone.
# Each delete costs 50 API quota units (of 10,000/day), so at most
# MAX_DELETES are deleted per run; the rest go on later runs.

set -euo pipefail

echots() { echo "cleanup: $*" | ts '[%Y-%m-%d %H:%M:%S %Z]'; }

ENV_PATH=~/brookcam/brookcam.env
source "$ENV_PATH"

API_BASE="https://www.googleapis.com/youtube/v3"
KEEP_DAYS="${YOUTUBE_KEEP_DAYS:-7}"
MAX_DELETES=30
DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

ACCESS_TOKEN=$(curl -s -X POST "https://oauth2.googleapis.com/token" \
  -d "client_id=$YOUTUBE_CLIENT_ID" \
  -d "client_secret=$YOUTUBE_CLIENT_SECRET" \
  -d "refresh_token=$YOUTUBE_REFRESH_TOKEN" \
  -d "grant_type=refresh_token" | jq -r '.access_token // empty')
if [[ -z "$ACCESS_TOKEN" ]]; then
  echots "WARNING: token refresh failed, skipping cleanup"
  exit 1
fi
auth_header="Authorization: Bearer $ACCESS_TOKEN"

# YouTube timestamps are UTC ISO 8601, so comparing the first 19 characters
# as strings orders them correctly (and ignores any fractional seconds).
CUTOFF=$(date -u -v-"${KEEP_DAYS}"d +"%Y-%m-%dT%H:%M:%S")

OLD=""
PAGE=""
while :; do
  RESPONSE=$(curl -s -G "$API_BASE/liveBroadcasts" -H "$auth_header" \
    --data-urlencode "part=id,snippet" \
    --data-urlencode "broadcastStatus=completed" \
    --data-urlencode "maxResults=50" \
    ${PAGE:+--data-urlencode "pageToken=$PAGE"})
  if [[ "$(echo "$RESPONSE" | jq 'has("items")')" != "true" ]]; then
    echots "WARNING: could not list broadcasts: $(echo "$RESPONSE" | jq -c '.error.message // .')"
    exit 1
  fi
  OLD+="$(echo "$RESPONSE" | jq -r --arg cutoff "$CUTOFF" '
    .items[]
    | select(.snippet.title | startswith("Brookcam - "))
    | (.snippet.actualEndTime // .snippet.scheduledStartTime // "") as $t
    | select($t != "" and $t[0:19] < $cutoff)
    | "\(.id)\t\($t[0:10])\t\(.snippet.title)"')"$'\n'
  PAGE=$(echo "$RESPONSE" | jq -r '.nextPageToken // empty')
  [[ -n "$PAGE" ]] || break
done

COUNT=$(printf "%s" "$OLD" | grep -c . || true)
if (( COUNT == 0 )); then
  $DRY_RUN && echots "nothing older than $KEEP_DAYS days"
  exit 0
fi

if $DRY_RUN; then
  echots "would delete $COUNT broadcast(s) that ended before $CUTOFF UTC:"
  printf "%s" "$OLD" | sed 's/^/    /'
  exit 0
fi

deleted=0
while IFS=$'\t' read -r id ended title; do
  [[ -n "$id" ]] || continue
  (( deleted < MAX_DELETES )) || break
  code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE \
    "$API_BASE/liveBroadcasts?id=$id" -H "$auth_header")
  if [[ "$code" == "204" ]]; then
    echots "deleted $id ($title, ended $ended)"
    deleted=$(( deleted + 1 ))
  else
    echots "WARNING: deleting $id failed (HTTP $code)"
  fi
done <<< "$OLD"

(( COUNT > deleted )) && echots "$(( COUNT - deleted )) more left for the next run"
exit 0
