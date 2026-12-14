# Brookcam

Powers the livestream of video at my tennis club

## Hardware

1. The camera is a [Reolink E1 Pro](https://reolink.com/us/product/e1-outdoor-pro/) outdoor camera which provides video via [RTSP](https://en.wikipedia.org/wiki/Real-Time_Streaming_Protocol).
1. This software runs on a Mac mini 
1. The camera is connected via WiFi and the Mac mini is connected to the WiFi router via Ethernet so they're on the same network
1. We're using the low resolution RTSP feed so the livestream is very little overhead on the Mac mini or ISP uplink. 4k resolution is possible but less reliable.

## YouTube

1. The club has a Google workspace and we created a YouTube channel and stream key
1. v1.0 used a manually-created (via the Go Live button) livestream.
1. v2.0 uses a manually-created scheduled livestream with autostart and autostop for less manual intervention.
1. v3.0 uses the YouTube Data API v3 to automatically create a fresh broadcast each morning. This fixes the "preparing stream" issue that occurred when YouTube's Go Live session got stuck after the overnight gap. See [SETUP.md](SETUP.md) for API configuration.
1. We disabled DVR recording, and enabled embedding since the video is embedded on the club web page.
1. Finished broadcasts stay on the channel as public videos, so `run.sh` calls `cleanup-broadcasts.sh` to delete ones that ended more than 7 days ago (set `YOUTUBE_KEEP_DAYS` in brookcam.env to change that). It only touches broadcasts titled "Brookcam - ...". Run `./cleanup-broadcasts.sh --dry-run` to see what it would delete.
1. Embedding has to be turned on after each broadcast goes live. In December 2026 new broadcasts started coming up with embedding off, and YouTube resets the setting when a broadcast goes live, so setting it at creation time doesn't stick. The API also rejects the broadcast's own `enableEmbed` setting (`invalidEmbedSetting`). `run.sh` therefore starts `ensure-embed.sh` in the background alongside ffmpeg: it waits for the broadcast to go live, sets the video's `embeddable` flag, and checks it is still on a minute later. Run `./ensure-embed.sh` by hand to fix the live broadcast, and `./check-embed.sh` to see the setting on recent broadcasts.

## Brookcam uploader

1. I started with [Open Broadcaster Studio](https://obsproject.com/) (OBS) but found it to be unstable. Every time I exited the app, it crashed and lost settings.
1. Once I realized that OBS is a frontend to [FFmpeg](https://ffmpeg.org/), I developed the brookcam script you see here. It started simple but got more complex as I discovered audio/video encoding quirks which caused YouTube to terminate the livestream.

## Availability

1. We keep the livestream up 24/7 using the YouTube Data API to create a new livestream when needed.
1. The Mac mini restarts on its own after a power cut, auto-logs into the `gm` account, and Login Items open `run.command` and `watchdog.command` in Terminal, which start `run.sh` and `watchdog.sh` — no remote login needed. See [SETUP.md](SETUP.md#surviving-a-reboot).

## Remote monitoring

1. The Mac mini is on a [Tailscale](https://tailscale.com/) VPN that I set up for remote management
1. The watchdog script uses [Pushover](https://pushover.net/) to send alerts to my phone when the livestream has been down for three checks.

## Security

1. Secrets (camera password, YouTube stream key, Pushover API key) are stored in an environment (env) file on the Mac mini which is not in this repo (via `.gitignore`)

## Version history

1. v1.0 tried to keep the livestream up 24/7 but network issues at the club made that problematic. The brookcam and watchdog scripts were run manually in Terminal, in the login session for the gm user
1. v2.0 uses launchd and a manually-created scheduled YouTube livestream to automatically start and stop the livestream. That way we can see court conditions during the daytime but skip the difficulties of keeping the stream up 24/7.
1. v3.0 uses the YouTube Data API v3 to create a fresh broadcast each morning automatically, eliminating the "preparing stream" problem that occurred when resuming after the overnight gap.
