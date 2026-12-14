#!/bin/bash
# Read-only diagnostic: list recent broadcasts with their embedding-related
# settings, to see when (and whether) new broadcasts stopped being embeddable.
# Makes only GET requests; changes nothing on YouTube.
#
# Usage: ./check-embed.sh [count]   (default 15 most recent broadcasts)

set -euo pipefail

source "$(dirname "$0")/lib.sh"
load_env
yt_auth || exit 1

COUNT="${1:-15}"

BROADCASTS=$(yt_get liveBroadcasts part=id,snippet,status,contentDetails \
  broadcastStatus=all broadcastType=all maxResults="$COUNT")

IDS=$(echo "$BROADCASTS" | jq -r '[.items[].id] | join(",")')
[[ -n "$IDS" ]] || { echo "no broadcasts found"; echo "$BROADCASTS"; exit 1; }

VIDEOS=$(yt_get videos part=status,contentDetails id="$IDS")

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
