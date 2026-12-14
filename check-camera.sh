#!/bin/bash
# Diagnose why ffmpeg cannot open the camera.
#
# Run it in a GUI Terminal (Screen Sharing, not ssh — an ssh session has its
# own Local Network permission context and will mislead you). It probes the
# internet, the camera's RTSP port with nc, and the RTSP stream with ffprobe,
# and says which of network, camera, or macOS Local Network privacy is to
# blame.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

ENV_PATH="$SCRIPT_DIR/brookcam.env"
[[ -f "$ENV_PATH" ]] || ENV_PATH=~/brookcam/brookcam.env
if [[ ! -f "$ENV_PATH" ]]; then
  echo "FAIL: env file not found ($ENV_PATH)"
  exit 1
fi
source "$ENV_PATH"

echo "context : uid=$(id -u) user=$(id -un) HOME=$HOME"
echo "ffmpeg  : $(command -v ffmpeg || echo 'NOT FOUND — check PATH')"
echo "camera  : $CAMERA_IP:554"
echo

# 1. Internet. NOT a local address, so Local Network privacy does not apply.
if curl -s -o /dev/null -m 8 https://www.googleapis.com/generate_204; then
  internet=ok
else
  internet=fail
fi
echo "internet: $internet"

# 2. Plain TCP to the camera's RTSP port, using nc. Note that nc is an
#    Apple-signed system binary and ffmpeg is not, and Local Network
#    permission is granted per binary — so nc succeeding says the camera is
#    up and routable, but says NOTHING about whether ffmpeg is allowed to
#    talk to it. That difference is the whole diagnosis below.
if nc -z -G 4 -w 4 "$CAMERA_IP" 554 2> /dev/null; then
  lan=ok
else
  lan=fail
fi
echo "lan (nc): $lan"

# 3. The real thing.
probe_out=$(ffprobe -v error -rtsp_transport tcp -timeout 8000000 \
  -show_entries stream=codec_name,width,height -of default=nw=1 \
  "rtsp://$CAMERA_USER:$CAMERA_PASSWORD@$CAMERA_IP:554/h264Preview_01_sub" 2>&1)
probe_rc=$?
if [[ $probe_rc -eq 0 ]]; then
  echo "rtsp    : ok"
else
  echo "rtsp    : fail"
fi
echo

echo "=== diagnosis ==="

# macOS does not report a blocked local-network connection as a permission
# error. It synthesises EHOSTUNREACH / ENETUNREACH instead, so a denied
# ffmpeg looks exactly like a unplugged camera.
blocked_signature='No route to host|Network is unreachable|Host is down'

if [[ $probe_rc -eq 0 ]]; then
  echo "Camera opens fine from this context."
  echo "$probe_out" | sed 's/^/  /'
elif [[ "$lan" == ok ]] && echo "$probe_out" | grep -qE "$blocked_signature"; then
  echo "BLOCKED BY LOCAL NETWORK PRIVACY."
  echo
  echo "nc reached $CAMERA_IP:554, so the camera is up and routable. ffmpeg,"
  echo "from this same context, was told 'no route to host'. Both cannot be"
  echo "true of the network — so this is macOS denying ffmpeg specifically."
  echo "nc is an Apple-signed system binary; Homebrew ffmpeg is not, and the"
  echo "permission is granted per binary."
  echo
  echo "Fix: System Settings > Privacy & Security > Local Network, enable"
  echo "Terminal, then close the run.command window and open it again."
  echo
  echo "$probe_out" | sed 's/^/  /'
elif [[ "$internet" == ok && "$lan" == fail ]]; then
  echo "The internet is reachable but the camera is not, and nc cannot reach it"
  echo "either. Most likely the camera is powered off, or CAMERA_IP is wrong."
elif [[ "$internet" == fail ]]; then
  echo "No internet either, so this is a plain network outage, not permissions."
  echo "The club's router does this overnight; run.sh retries every 5 minutes."
else
  echo "TCP to port 554 succeeds and the failure does not look like a privacy"
  echo "block. Check credentials or the stream path:"
  echo "$probe_out" | sed 's/^/  /'
fi
