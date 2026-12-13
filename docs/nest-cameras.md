# Nest camera recovery on NASA

Home Assistant connects to Google Nest for its own live view and events. Frigate's
bundled go2rtc uses a separate copy of the Google refresh token for
`front_door`. Reauthenticating Home Assistant leaves Frigate's copy as it was.

## Restore the affected path

1. Open [Home Assistant](https://homeassistant). Check **Settings → Devices &
   services → Nest** for a reauthentication prompt. If prompted, reauthenticate
   the existing integration with the Google account linked to the home, allow
   camera access, and open the Nest camera entity's live view.
2. Open [Frigate](https://frigate) and check the front door live view. If go2rtc
   reports `invalid_grant` after Home Assistant is working, replace only
   `refresh_token` in the existing `go2rtc.streams.front_door` Nest source.
   Retrieve it from the following command on a private NASA administrator
   terminal. Use a terminal without session recording and keep the token out of
   chat, shell arguments, and Git.

   ```sh
   sudo /run/current-system/sw/bin/nest-frigate-refresh-token
   ```

   In **Settings → Configuration Editor**, save and restart Frigate. The
   restart briefly interrupts all Frigate recording. If Google accepts the
   existing token and only Frigate is stalled, use Frigate's **Restart**
   action once to rebuild the go2rtc session with the existing credentials.
   Confirm that the front door receives video and that it still works after
   at least ten minutes, beyond the initial Nest streaming session.
3. Press the doorbell and check that Home Assistant receives the event. If
   live view works but the event is missing, check the Device Access Pub/Sub
   topic. Topics under `projects/sdm-prod/topics/` stopped receiving new events
   on November 30, 2026. Use **Nest → Reconfigure** to select or create a topic
   in the linked Google Cloud project and verify its subscription.
   [Home Assistant Nest troubleshooting](https://www.home-assistant.io/integrations/nest/#troubleshooting)

## Diagnose a recurrence

The NASA `nest-camera-health` timer reads Frigate's internal stats about once
a minute. The journal records the first failed sample, failures persisting for
three consecutive samples of the same status, and recovery after three good
samples. It distinguishes zero camera FPS from unavailable or missing stats.
A successful sample means Frigate is currently receiving frames. Home Assistant
live view and event delivery still need their own checks.

```sh
nasa-journalctl -u nest-camera-health --since '7 days ago' --no-pager
nasa-journalctl -u docker-home-assistant -u docker-frigate \
  --since '30 minutes ago' --no-pager
```

Use the first failed sample to narrow the application log window. For go2rtc,
check **Frigate → System → Logs → go2rtc**. Capture the timestamp, affected
camera, and error code before restarting. go2rtc messages can include credential
URLs, so share only the error category and timestamp.

| Evidence | Where to look |
| --- | --- |
| `invalid_grant` or token expired/revoked | Check Google Auth Platform → Audience → Publishing status. External apps in Testing can issue tokens that expire after seven days. If still in Testing, publish to Production and reauthenticate once more. Compare the next failure time to the new token's authorization time. |
| Home Assistant works, Frigate reports `invalid_grant` | Update Frigate's stored refresh token using the recovery steps. |
| `invalid_client` | Check whether the OAuth client ID or secret changed before replacing the refresh token. |
| HTTP 429 or quota exhaustion | Check SDM API quota and the rate of stream creation and renewal attempts around the outage. |
| RTSP timeout, missing H.264 dimensions, or zero FPS | Check the go2rtc producer and whether the camera works in Google Home and the native Home Assistant Nest entity. Treat the Frigate error as a stream symptom until go2rtc or Google identifies the cause. |
| Video works and doorbell events are absent | Check the Pub/Sub topic and subscription independently. |

If failures cluster about five or ten minutes after a fresh stream, check for a
go2rtc Nest session-extension problem. Frigate's bundled go2rtc 1.9.14 attempts
one scheduled extension per producer. Repeated dropouts on that cadence are a
reason to test a go2rtc build with the upstream Nest lifecycle fix on an isolated
instance before changing production.
[go2rtc Nest extension issue](https://github.com/AlexxIT/go2rtc/issues/2319)

[Google Device Access authorization errors](https://developers.google.com/nest/device-access/reference/errors/authorization)
