# Brookcam Mac app plan

A native Mac app to replace the shell scripts in this repo, so that someone who
doesn't program can run the livestream, and so problems can be diagnosed without
reading logs.

UI mockups: https://claude.ai/artifact/BgNGQEMA8hoDgnWkb8GFkH

## Decisions

- **One main window plus Settings (⌘,).** No menu bar icon for now. The main
  window answers "is the stream up, and if not, where is it broken?" Settings
  has four tabs: Camera, YouTube, Watchdog and General.
- **Self-contained.** No Homebrew dependencies. ffmpeg is built from source and
  bundled inside the app. The watchdog calls the YouTube Data API directly
  instead of using `yt-dlp`, and `jq` and `ts` aren't needed.
- **24/7 streaming only.** No daylight-hours schedule; that was unreliable
  before.
- **Low-res camera feed only** (640×360 sub stream), to spare the Mac and the
  club uplink, and for privacy: faces can't be made out. The encoder settings
  are shown read-only and can't be edited.
- **Signed and notarized** with the user's Apple Developer ID. A stable
  signature also means macOS remembers the Local Network permission across
  updates.
- **Secrets in the Keychain** instead of `brookcam.env`.
- **Full Xcode**, built from the terminal with `xcodebuild`. The app lives in
  `app/`, and the scripts stay in place until the app has proven itself.

## UI summary

**Main window**
- Camera snapshot with a LIVE / OFFLINE / STOPPED badge.
- Status headline, broadcast details, Start/Stop streaming and Restart buttons.
- Pipeline tiles: **Camera → Encoder → Internet → YouTube**.
  - The Camera tile shows the checks: on network, Local Network permission,
    video.
  - The Internet tile is the `googleapis.com` check. When it fails, it also
    checks whether the router answers.
  - The YouTube tile covers the broadcast and stream health. Embedding being
    off is an error state of this tile.
- Watchdog card with the last two hours of checks, and a "Today" list of events
  in plain English.
- Status colours are a stoplight: green OK, orange degraded or retrying, red
  down, grey stopped. Red is never used to mean "live". The Stop button stays
  red because it's a destructive action, not a status.

**Settings › Camera:** address, username, password (Keychain). Test camera grabs
one frame over RTSP and shows it, with a one-line result. "Show details…" opens
a read-only Video settings sheet (feed, 1440p, 20 fps, VideoToolbox, 9 Mbps,
silent AAC, RTMP output) with a "Copy ffmpeg command" button that leaves out
the password and stream key.

**Settings › YouTube:** a YouTube account card (Sign in with Google / Sign out),
the broadcast title template, privacy and stream key. Housekeeping: keep
allowing embedding, and delete finished broadcasts after N days. Button: Open
YouTube Studio.

**Settings › Watchdog:** check interval, what counts as down, restart on
failure, alert after N failures, Pushover token and user key, which events to
notify about, and Send test alert.

**Settings › General:**
- Startup: open at login, start streaming on open, a Login Items check, and a
  warning if automatic login is off.
- Troubleshooting: Show log in Finder, Copy diagnostic report (redacted, like
  `status.sh`), Check recent broadcasts…

**About box:** the standard macOS About panel, with the version, the ffmpeg LGPL
notice and a link to the source code.

## Steps

Each step leaves something that runs and can be checked.

1. **Project skeleton.** A SwiftUI app in `app/` with the main window and the
   Settings tabs showing placeholder content. Developer ID signing,
   `NSLocalNetworkUsageDescription` in `Info.plist`, open at login via
   `SMAppService`, a credits file for the About box, and an `xcodebuild` build
   from the terminal.
2. **Bundled ffmpeg.** A script that builds a minimal LGPL ffmpeg from source
   with RTSP input, FLV/RTMP output, `h264_videotoolbox`, native AAC and
   `anullsrc`. Bundle it as a signed helper inside the app, and confirm that the
   Local Network permission is attributed to Brookcam. This is the riskiest
   step, so it comes early.
3. **Camera.** The Camera tab with the password in the Keychain, the Test camera
   frame grab, the read-only Video settings sheet, and the snapshot preview in
   the main window.
4. **YouTube.** Google OAuth with a loopback redirect, replacing
   `setup-oauth.sh`. Then broadcast create/reuse/replace
   (`create-broadcast.sh`), keeping embedding on (`ensure-embed.sh`), cleanup
   (`cleanup-broadcasts.sh`) and the Check recent broadcasts sheet
   (`check-embed.sh`).
5. **Streaming.** The supervisor loop from `run.sh`: wait for the network (three
   good checks in a row), restart with the 30 s and 5 min back-offs, write a
   redacted log, and refuse to start if `run.sh` or another ffmpeg is already
   using the camera.
6. **Main window and watchdog.** Live pipeline tiles, the Today events list, and
   the watchdog using the YouTube API (`liveBroadcasts` status and
   `liveStreams` health) with Pushover alerts. Then the diagnostic report in
   General.

## Switching over

Once the app has run reliably on the Mac mini:
- Remove `run.command` and `watchdog.command` from Login Items.
- Turn on "Open Brookcam when the Mac starts" in the app.
- Keep automatic login for the `gm` account turned on.
