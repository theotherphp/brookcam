# YouTube API Setup Guide

One-time setup to enable create-broadcast.sh.

## 1. Create a Google Cloud Project

1. Go to [Google Cloud Console](https://console.cloud.google.com/)
2. Sign in with the club's Google Workspace account
3. Click **Select a project** > **New Project**
4. Name it something like "Brookcam" and click **Create**
5. This is free — no billing required for the YouTube Data API at our usage level

## 2. Enable the YouTube Data API v3

1. In the Cloud Console, go to **APIs & Services** > **Library**
2. Search for "YouTube Data API v3"
3. Click on it and click **Enable**

## 3. Configure the OAuth Consent Screen

1. Go to **APIs & Services** > **OAuth consent screen**
2. Choose **Internal** (available because you're on Google Workspace)
   - Internal means only users in your organization can authorize
   - This avoids the 7-day refresh token expiry that affects External apps in "testing" mode
3. Fill in the required fields:
   - App name: "Brookcam"
   - User support email: your email
   - Developer contact: your email
4. Click **Save and Continue** through the remaining steps
5. Add the scope: `https://www.googleapis.com/auth/youtube`

## 4. Create OAuth Credentials

1. Go to **APIs & Services** > **Credentials**
2. Click **+ Create Credentials** > **OAuth client ID**
3. Application type: **Desktop app**
4. Name: "Brookcam Mac mini"
5. Click **Create**
6. Click **Download JSON** — save the `client_secret_*.json` file
7. Transfer this file to the Mac mini (e.g., via AirDrop or scp)

## 5. Run the Setup Script

On the Mac mini, with the club manager present (they need to authorize in the browser):

```bash
# Install jq if not already present
brew install jq

# Run setup — pass the path to the downloaded JSON file
./setup-oauth.sh ~/Downloads/client_secret_*.json
```

The script will:
1. Open a browser for Google authorization
2. Ask you to paste the redirect URL
3. Exchange the code for OAuth tokens
4. Save credentials to `brookcam.env`

## 6. Test It

```bash
# Create a test broadcast
./create-broadcast.sh

# Check YouTube Studio — you should see a new scheduled broadcast
# Start ffmpeg — it should auto-transition to live
```

## Troubleshooting

**"Token has been expired or revoked"**
- If using an **External** OAuth consent screen in testing mode, refresh tokens expire after 7 days
- Fix: Switch to **Internal** (requires Google Workspace), or publish the app
- Workaround: Re-run `setup-oauth.sh` to get a new refresh token

**"Access Not Configured" or 403 errors**
- Make sure YouTube Data API v3 is enabled in the Cloud Console

**"No live streams found"**
- Create a stream in YouTube Studio first (Go Live > Stream > get a stream key)
- The stream key in YouTube Studio must match `YOUTUBE_STREAM_KEY` in `brookcam.env`

**Quota exceeded (403)**
- The free quota is 10,000 units/day; we use ~300/day
- Check usage at **APIs & Services** > **Dashboard** in Cloud Console

---

## Operational Lessons Learned

### Broadcast vs. Stream

YouTube has two separate concepts that are easy to confuse:

- **Stream**: A persistent RTMP ingest endpoint with a fixed stream key. There is one of these and it never changes.
- **Broadcast**: A schedulable video event that is bound to a stream. `create-broadcast.sh` creates a fresh one each day.

ffmpeg sends RTMP data to the **stream key**. YouTube routes that to whichever **broadcast** is currently bound to the stream. If no broadcast is active, viewers see "video unavailable" even though ffmpeg is running fine.

### AutoStart is unreliable on reused broadcasts

`enableAutoStart: true` is supposed to transition a broadcast from `upcoming` to `live` automatically when RTMP data arrives. In practice this works reliably for freshly created broadcasts but not always for broadcasts that have been disconnected and reconnected. When it fails, ffmpeg streams happily to YouTube but viewers see "video unavailable".

The fix in `create-broadcast.sh`:
- If any broadcast is already **active**, skip creation entirely and let ffmpeg reconnect — YouTube keeps the existing broadcast live
- If a broadcast is stuck in **upcoming**, delete it and create a fresh one — this gives autoStart a clean slate

Do not check for an existing broadcast by title/date alone — a previous day's broadcast may still be active after an overnight disconnect, and creating a new one alongside it causes the "video unavailable" problem.

### Network outages at the club

The club's router occasionally drops DNS resolution overnight, causing both `create-broadcast.sh` (OAuth calls) and ffmpeg (RTMP connection) to fail immediately. This is normal and self-resolving. The 5-minute retry delay in `run.sh` for fast-exit sessions (under 30 seconds) handles this gracefully.

### The watchdog and yt-dlp n-challenge warnings

The watchdog uses `yt-dlp` to check whether the stream is live. yt-dlp may print warnings about failing to solve YouTube's "n challenge" (an anti-bot measure for download URLs). These warnings are harmless — they do not affect the `is_live` metadata field that the watchdog checks. The final output (`True` or `False`) is reliable.

### What "Broken pipe" on the RTMP output means

When YouTube closes the RTMP connection on its end, ffmpeg exits with `Broken pipe` errors on the output. This is normal and expected — it just means YouTube dropped the connection. The restart loop in `run.sh` handles it. The `Failed to update header` messages that follow are also harmless (they are ffmpeg trying to finalise an FLV container over a non-seekable network connection).

### Embedding has to be set after the broadcast goes live

The club web page embeds the stream, so every broadcast's video must have **Allow embedding** on. Three things about YouTube make this awkward:

- **The default changed.** Until Dec 14, 2026 new broadcasts came up embeddable. From then on they came up with embedding off, with no announcement and no channel setting to change it (there is no "Allow embedding" in Upload defaults).
- **YouTube resets the flag at go-live.** Setting the video's `status.embeddable` right after creating the broadcast is accepted, but the flag is reset to the default when the broadcast transitions to live. Set while live, it sticks.
- **Only the video's flag can be written.** `liveBroadcasts` has no `status.embeddable` (it is silently ignored on insert), and updating `contentDetails.enableEmbed` fails with `invalidEmbedSetting`. `enableEmbed` simply mirrors the video's `status.embeddable`, which is set with `videos.update`.

So `run.sh` starts `ensure-embed.sh` in the background just before ffmpeg. It polls every 15 seconds until the broadcast is live, turns embedding on if it is off, and exits once it has stayed on for about a minute (gives up after 15 minutes if the broadcast never goes live). Its log lines start with `embed:`; a healthy start looks like:

```
embed: broadcast XXXX is live, checking embedding
embed: embedding is off on XXXX, turning it on: true
embed: embedding confirmed on XXXX
```

If the web page says embedding is disabled:

```bash
./check-embed.sh        # embedding flags on the 15 most recent broadcasts
./ensure-embed.sh       # turn it on for the live broadcast now
```

Or in YouTube Studio: open the live video > Edit > Show more > tick **Allow embedding**. The web page embeds `youtube.com/embed/live_stream?channel=...`, which always shows whatever broadcast is currently live, so a new broadcast needs the flag again.

### Only one run.sh at a time

Two `run.sh` loops fight over the camera and the stream key and create competing broadcasts; on Dec 14, 2026 two were found running (the same day embedding broke, but that turned out to be a separate YouTube change). Possible causes are a second `run.command` started by hand, or a Terminal window restored at login ("Reopen windows when logging back in") alongside the Login Item. The old launchd agents were another, which is why `status.sh` still checks for leftovers.

`run.sh` now takes a lock at `/tmp/brookcam-run.lock` (a directory, since `mkdir` is atomic and macOS has no `flock`) holding its PID. A second copy logs `ERROR: run.sh is already running (pid N), exiting.` and exits. The lock is removed when `run.sh` exits, including when its window is closed; a lock left by a `run.sh` that died without cleaning up is detected by its PID (`Removing stale lock`) and replaced, and `/tmp` is cleared on reboot anyway.

Note that `run.sh` keeps the lock until ffmpeg exits, so killing only `run.sh` does not free it until its ffmpeg is gone too. Closing the window stops both.

### Running the scripts

- At login, Login Items open `run.command` and `watchdog.command` in Terminal (see "Surviving a reboot" below). Each runs its script in the foreground of its own window, so they can be stopped and restarted independently.
- To restart the stream, close the `run.command` window (that stops ffmpeg too) and double-click `~/brookcam/run.command`. `run.sh` holds a lock, so a second copy started while one is running exits with `ERROR: run.sh is already running`.
- To debug by hand, close the windows and run `./run.sh` and `./watchdog.sh` in separate terminal tabs (e.g. via macOS Screen Sharing over Tailscale). Stop the watchdog when examining logs so it does not restart ffmpeg mid-investigation.

---

## Surviving a reboot

The Mac mini loses power and reboots occasionally. Three things have to be true for the stream to come back without anyone logging in over Tailscale.

### 1. The Mac powers itself back on

```bash
sudo pmset -a autorestart 1     # power back on after a power failure
sudo pmset -a sleep 0 disksleep 0 displaysleep 0
sudo pmset -a womp 1            # wake for network access
```

### 2. It logs into the GUI session automatically

System Settings > Users & Groups > **Automatic login** > select the `gm` user.

This is not optional. ffmpeg needs a logged-in Aqua session for two reasons: `h264_videotoolbox` hardware encoding, and Local Network access to the camera. A LaunchDaemon running as root at boot has neither, which is why the first attempt at this (commit `b700e7d`) was reverted with "ffmpeg can't see the camera in that network env."

**FileVault must be off**, or the Mac will sit at the unlock screen after a power cut and never reach the desktop. Automatic login is disabled while FileVault is enabled.

### 3. Login Items start the scripts in Terminal

1. System Settings > General > **Login Items & Extensions**
2. Under "Open at Login", click **+** and add:
   - `~/brookcam/run.command`
   - `~/brookcam/watchdog.command`
3. Log out and back in — two Terminal windows should open and start streaming

**Do not add Terminal.app itself to Login Items** — that just opens an empty window. Add the two `.command` files; macOS opens `.command` documents with Terminal.app, which is the entire point.

**Why Terminal and not launchd.** Since macOS Sequoia a process needs permission to reach devices on the local network, and the permission is attributed to the **responsible process**. Started from Terminal, Terminal.app is responsible, and it holds the grant. Started by launchd, the bare `ffmpeg` binary is responsible and has no grant, and there is no reliable way to give it one: an entry only appears in Privacy & Security after a denial, and `tccutil` cannot grant to a binary with no bundle identifier. An earlier version used launchd agents (`install-launchd.sh`, removed in Dec 2026) and hit exactly this. The trade-off is losing launchd's `KeepAlive`; in practice `run.sh` and `watchdog.sh` loop forever and only stop if someone closes the window.

If the first Terminal launch prompts about allowing access to devices on the local network, say yes. If it was denied at some point, toggle Terminal back on in System Settings > Privacy & Security > Local Network. (`tccutil reset LocalNetwork com.apple.Terminal` is reported to re-trigger the prompt, but the exact service name was not verified here — use the UI if tccutil rejects it.)

**A blocked connection does not look like a permission error.** macOS synthesises `No route to host` (`EHOSTUNREACH`) or `Network is unreachable` (`ENETUNREACH`) instead of admitting the denial, so a denied ffmpeg is indistinguishable from an unplugged camera if you only read the ffmpeg log. `./check-camera.sh` (run in a GUI Terminal, not over ssh) tells them apart: it probes with `nc` as well, and `/usr/bin/nc` is Apple-signed while Homebrew's `ffmpeg` is not, and **the permission is granted per binary**. `nc` reaching the camera while `ffmpeg` gets "no route to host" at the same moment is proof of a privacy block.

**Checking whether it is running:** `grep brookcam` will **not** find it. `run.command` execs `./run.sh` with a relative path, and ffmpeg's arguments are the RTSP and RTMP URLs, so neither command line contains the string "brookcam". Use `./status.sh`, or:

```bash
pgrep -fl 'run\.sh|watchdog\.sh' ; pgrep -x ffmpeg
tail -f ~/Library/Logs/brookcam.log
```

The wrappers tee to `~/Library/Logs/brookcam.log` and `brookcam-watchdog.log`, so output is both visible in the windows and greppable afterwards. Each truncates itself past ~50MB.

`run.sh` waits for the network before each attempt (`wait_for_network`): both `googleapis.com` and the camera's RTSP port must answer three checks in a row, because right after boot the network can come up and drop again for a moment. Login Items fire before WiFi/Ethernet is up, and `run.sh` treats a sub-30-second exit as a network problem and sleeps 5 minutes — so without the wait, every reboot cost a five minute outage. (`watchdog.command` still has its own simpler wait, which is fine since it only needs the internet.) The signature of that race in the log is the *token refresh* failing alongside the camera: `googleapis.com` is not a LAN address, so if it fails too, the problem is that the network is not up yet, not Local Network privacy.

Also note that `run.sh` sleeps 5 seconds between creating the broadcast and starting ffmpeg, so "ffmpeg NOT running" in a single `status.sh` sample is not conclusive. Check twice.

### Credentials in logs

ffmpeg echoes the full input URL on every error, so `rtsp://admin:PASSWORD@...` lands in the log on each failed connection, and the output URL carries the YouTube stream key. The `.command` wrappers pipe through a `redact()` filter that rewrites both before anything reaches the screen or the log file. `sed -l` keeps it line-buffered so `tail -f` still works live.

This matters mainly because logs get pasted when asking for help. Old logs written before the filter existed still contain the real values:

```bash
# scrub in place
sed -i '' -E 's|(rtsp://[^:/@]+):[^@]+@|\1:REDACTED@|g; s|(rtmp://[^ ]*/live2/)[^ ]*|\1REDACTED|g' \
  ~/Library/Logs/brookcam*.log
# or just delete them
rm ~/Library/Logs/brookcam*.log
```

The `fail-*.rtf` captures in the repo directory also contain the camera password. They are gitignored, so they never reached GitHub, but they are readable on disk.

### Verifying

The honest test is a real reboot, done while you are on site or on Tailscale:

```bash
sudo reboot
# wait ~2 minutes, then
./status.sh
```
