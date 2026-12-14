#!/bin/bash
# Read-only diagnostic: list recent broadcasts with their embedding-related
# settings, to see when (and whether) new broadcasts stopped being embeddable.
# Makes only GET requests; changes nothing on YouTube.
#
# Usage: ./check-embed.sh [count]   (default 15 most recent broadcasts)

set -euo pipefail

ENV_PATH=~/brookcam/brookcam.env
source "$ENV_PATH"

API_BASE="https://www.googleapis.com/youtube/v3"
COUNT="${1:-15}"

ACCESS_TOKEN=$(curl -s -X POST "https://oauth2.googleapis.com/token" \
  -d "client_id=$YOUTUBE_CLIENT_ID" \
  -d "client_secret=$YOUTUBE_CLIENT_SECRET" \
  -d "refresh_token=$YOUTUBE_REFRESH_TOKEN" \
  -d "grant_type=refresh_token" | jq -r '.access_token // empty')
[[ -n "$ACCESS_TOKEN" ]] || { echo "token refresh failed"; exit 1; }
auth_header="Authorization: Bearer $ACCESS_TOKEN"

BROADCASTS=$(curl -s -G "$API_BASE/liveBroadcasts" -H "$auth_header" \
  --data-urlencode "part=id,snippet,status,contentDetails" \
  --data-urlencode "broadcastStatus=all" \
  --data-urlencode "broadcastType=all" \
  --data-urlencode "maxResults=$COUNT")

IDS=$(echo "$BROADCASTS" | jq -r '[.items[].id] | join(",")')
[[ -n "$IDS" ]] || { echo "no broadcasts found"; echo "$BROADCASTS"; exit 1; }

VIDEOS=$(curl -s -G "$API_BASE/videos" -H "$auth_header" \
  --data-urlencode "part=status,contentDetails" \
  --data-urlencode "id=$IDS")

echo "Raw video status for the most recent broadcast:"
echo "$VIDEOS" | jq '.items[0] | {id, status, contentRating: .contentDetails.contentRating}'
echo

printf "%-13s %-34s %-9s %-8s %-11s %-11s %-9s %s\n" \
  ID TITLE LIFECYCLE PRIVACY EMBEDDABLE ENABLEEMBED KIDS AGE_RESTRICTED
jq -r -n --argjson b "$BROADCASTS" --argjson v "$VIDEOS" '
  ($v.items | map({key: .id, value: .}) | from_entries) as $vid
  | $b.items[]
  | ($vid[.id] // {}) as $x
  | [ .id,
      (.snippet.title[0:34]),
      .status.lifeCycleStatus,
      .status.privacyStatus,
      ($x.status.embeddable | tostring),
      (.contentDetails.enableEmbed | tostring),
      ($x.status.madeForKids | tostring),
      (($x.contentDetails.contentRating.ytRating // "") == "ytAgeRestricted" | tostring)
    ] | @tsv' |
  while IFS=$'\t' read -r id title life priv emb ee kids age; do
    printf "%-13s %-34s %-9s %-8s %-11s %-11s %-9s %s\n" \
      "$id" "$title" "$life" "$priv" "$emb" "$ee" "$kids" "$age"
  done
