# Shared helpers. Source it from the other scripts:
#   source "$(dirname "$0")/lib.sh"
#
# Requires: jq, ts (brew install jq moreutils)

BROOKCAM_ENV=~/brookcam/brookcam.env
YT_API="https://www.googleapis.com/youtube/v3"

# Timestamped log line. Set LOG_TAG (e.g. "embed: ") to prefix every line
# from one script, so its output can be told apart in the shared log.
echots() { echo "${LOG_TAG:-}$*" | ts '[%Y-%m-%d %H:%M:%S %Z]'; }

load_env() {
  if [[ ! -f "$BROOKCAM_ENV" ]]; then
    echots "env file not found: $BROOKCAM_ENV"
    exit 1
  fi
  source "$BROOKCAM_ENV"
}

# --- YouTube API ---

# Exchange the refresh token for an access token and set YT_AUTH (the
# Authorization header for yt_get / yt_send). Logs why and returns 1 on
# failure, including when the network is down.
yt_auth() {
  local resp token
  if ! resp=$(curl -s -m 20 -X POST "https://oauth2.googleapis.com/token" \
      -d "client_id=$YOUTUBE_CLIENT_ID" \
      -d "client_secret=$YOUTUBE_CLIENT_SECRET" \
      -d "refresh_token=$YOUTUBE_REFRESH_TOKEN" \
      -d "grant_type=refresh_token"); then
    echots "ERROR: token refresh failed: could not reach oauth2.googleapis.com"
    return 1
  fi
  token=$(echo "$resp" | jq -r '.access_token // empty' 2> /dev/null)
  if [[ -z "$token" ]]; then
    echots "ERROR: token refresh failed: $resp"
    return 1
  fi
  YT_AUTH="Authorization: Bearer $token"
}

# GET a resource with URL-encoded query parameters; prints the JSON response.
#   yt_get liveBroadcasts part=id,status broadcastStatus=active
yt_get() {
  local resource="$1" param args=()
  shift
  for param in "$@"; do args+=(--data-urlencode "$param"); done
  curl -s -G "$YT_API/$resource" -H "$YT_AUTH" ${args[@]+"${args[@]}"}
}

# POST/PUT/DELETE, with an optional JSON body; prints the response (empty on
# a successful DELETE).
#   yt_send PUT "videos?part=status" "$json"
yt_send() {
  local method="$1" resource="$2" body="${3:-}" args=()
  [[ -n "$body" ]] && args=(-d "$body")
  curl -s -X "$method" "$YT_API/$resource" -H "$YT_AUTH" \
    -H "Content-Type: application/json" ${args[@]+"${args[@]}"}
}

# --- Terminal wrappers (run.command, watchdog.command) ---

# ffmpeg echoes the full input URL on every error, and the output URL carries
# the YouTube stream key. Strip both before anything is written to disk or the
# screen — otherwise the camera password ends up in the log, and in any log you
# paste while asking someone for help. -l keeps sed line-buffered so tail -f
# still works live.
redact() {
  sed -l -E 's|(rtsp://[^:/@]+):[^@]+@|\1:REDACTED@|g; s|(rtmp://[^ ]*/live2/)[^ ]*|\1REDACTED|g'
}

# Run a command with its output redacted, shown, and appended to LOGFILE.
# The log is truncated once it passes ~50MB.
#   run_logged ~/Library/Logs/brookcam.log ./run.sh
run_logged() {
  local log="$1"
  shift
  mkdir -p "$(dirname "$log")"
  if [[ -f "$log" && $(stat -f%z "$log") -gt 52428800 ]]; then
    : > "$log"
  fi
  "$@" 2>&1 | redact | tee -a "$log"
}
