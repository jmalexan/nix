# Nest doorbell relay on NASA

Frigate's bundled go2rtc remains the shared restreamer. A second, Nest-only
instance can renew the Nest WebRTC session more than once. It is pinned to go2rtc
1.10.0 plus the two commits from [go2rtc #2351](https://github.com/AlexxIT/go2rtc/pull/2351).
1.10.0 includes keyframe and WebRTC receiver fixes, but unpatched go2rtc only
extends the five-minute Nest session once. Remove the patch when a release
includes equivalent renewal fixes and passes the live soak below.

## Cutover

1. Deploy the NASA NixOS configuration. This doesn't edit Frigate's live YAML
   or restart Frigate for the cutover. `frigate-nest-seed` copies the existing
   direct `go2rtc.streams.front_door` Nest URL once into
   `/var/lib/frigate-nest/go2rtc.yaml` (root-only). The relay uses it as a systemd
   credential and won't open a Google session until Frigate starts consuming it.
   If seeding fails, leave Frigate alone and check the seed service journal.
2. Confirm `frigate-nest.service` is active and its logs report an RTSP listener
   on `172.17.0.1:8556`. Only the Docker bridge can reach it; the diagnostics API
   is host-loopback only and may contain credential-bearing URLs. Don't paste
   the API response or the YAML into logs, tickets, or chat.
3. In [Frigate](https://frigate) → Settings → Configuration editor, replace
   **only** `go2rtc.streams.front_door` with:

   ```yaml
   front_door:
     - rtsp://host.docker.internal:8556/front_door
   ```

   Leave `go2rtc.preload.front_door`, the `cameras.front_door` definition, Ring,
   and Eufy alone. Save and restart Frigate (brief interruption to all feeds).
   Don't list both direct Nest and the relay as sources; that risks opening two
   Google sessions.
4. Confirm both Nest and Eufy return to their usual camera FPS. Watch for at
   least 75 minutes to cross several session renewals and an OAuth access-token
   refresh; check `docker-frigate` for front-door no-frame/restart messages and
   `frigate-nest` for restarts. If convenient, also verify a new front-door clip.
   Local build and startup tests cannot verify Google's live stream extensions.

## Investigate a dropout

The relay temporarily emits `nest_diag` records. These diagnostics don't change
renewal, retry, or reconnect behavior. From `robots`:

```sh
nasa-journalctl -u frigate-nest.service -g nest_diag --since '6 hours ago' -o short-iso
nasa-journalctl -u docker-frigate.service -g 'No frames received from front_door' --since '6 hours ago' -o short-iso
```

- Start at the most recent `event=session_start`. The numeric `session` is a
  process-local correlation number, not a Google identifier. It can repeat after
  a relay restart.
- `event=renew` reports extension success/failure and the remaining stream
  lease. `event=token_refresh_check` reports the OAuth refresh attempt (which
  can reuse an unexpired token) and the remaining token lifetime. `ttl_known=false`
  means no expiry was available; `http_status=0` means no HTTP error was recorded.
- `event=media` samples the peer and ICE connection state and cumulative inbound
  audio/video packet counts every 20 seconds. If renewal failed and counts stopped
  near the last known expiry, investigate renewal. If renewal succeeded and the
  peer stayed connected but counts stopped, investigate inbound media delivery.
  If inbound video counts still rise while Frigate has no frames, look at the
  relay's track forwarding or restream instead.

The `nest_diag` lines include no stream URLs, device IDs, SDP, raw response bodies,
credentials, or media. Don't enable full protocol debug logging for this. Remove
`GO2RTC_NEST_DIAGNOSTICS` from the service once the evidence is collected.

## Media inactivity watchdog

The Nest-only relay adapts the watchdog from [go2rtc #2516](https://github.com/AlexxIT/go2rtc/pull/2516).
It checks incoming RTP every five seconds, independent of WebRTC connection
state. If neither audio nor video packets advance for 30 seconds, it closes
only that WebRTC peer. go2rtc's existing producer reconnect logic opens its
replacement; neither Frigate nor the relay process is restarted. A replacement
that is also silent gets 60 seconds, then 120 seconds on subsequent attempts.
Any new media resets that per-camera backoff. This doesn't change Google lease
renewal, affect short pauses, or handle video-only stalls if audio still flows.

To verify a real recovery after deployment, look for `nest_watchdog`, a new
`event=session_start`, and increasing video packet counts in `nest_diag`. Then
check that Frigate stops reporting missing front-door frames. A quiet soak tests
for false triggers but doesn't prove recovery; don't force an outage on NASA
just to exercise it. To roll back only the watchdog, remove
`GO2RTC_NEST_MEDIA_WATCHDOG` from the relay unit and deploy; leave the Frigate
source and renewal patch intact.

## Rollback and credential rotation

To roll back the cutover, get the original direct `nest:?...` URL from the
root-only relay config using approved host access or the owner's shell. Restore
only `go2rtc.streams.front_door` in Frigate and save/restart. **Do this before
removing the relay service.** Frigate's UI-owned config survives NixOS rollbacks.

After cutover, `/var/lib/frigate-nest/go2rtc.yaml` holds the Nest credentials;
retain it in a private backup. If Nest credentials change, update this file
privately and restart `frigate-nest.service` so systemd reloads its credential.
This interrupts only the Nest source. The seeder deliberately never overwrites
an existing relay config.
