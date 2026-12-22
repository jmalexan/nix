# NAS backups and restore

The NAS writes database snapshots before the Backblaze restic job starts. The
`database-backup` unit requires `/Data/smb` to be mounted and atomically writes:

- `/Data/smb/Internal/Backups/databases/hass.dump`
- `/Data/smb/Internal/Backups/databases/immich.dump`

Home Assistant is dumped through the host PostgreSQL service. Immich is dumped
through its PostgreSQL container. The regular restic job then includes these
files with the rest of the protected data.

Check the most recent preparation and off-site backup with:

```console
systemctl status database-backup.service restic-backups-backblaze.service
journalctl -u database-backup.service -u restic-backups-backblaze.service
```

## Restore outline

1. Stop the application that owns the target database.
2. Restore the selected `.dump` file from restic to a temporary path.
3. Create or empty the target database as appropriate.
4. Restore with `pg_restore --clean --if-exists --no-owner` using the same
   PostgreSQL major version as the target. For Immich, run `pg_restore` inside
   the database container; for Home Assistant, run it as the host `postgres`
   user.
5. Start the application and verify migrations, logs, and representative data.

Always rehearse the exact commands against a disposable database first. A
successful backup job proves that bytes were stored, not that a particular
application release can restore them cleanly.

## Immich major upgrades

The [Immich v4 rollout](https://immich.app/blog/v4-migration) kept PostgreSQL 14
in place. It changed the server and machine-learning images together and added
an expendable `/var/cache/immich` mount for the server, separate from the ML cache.

- Before merging, verify the latest `database-backup` and Backblaze runs succeeded
  and record the pre-upgrade restic snapshot ID. If it is too old to use for
  recovery, have an authorized administrator run a fresh backup first.
- After activation, confirm `/api/server/version` on the private Immich endpoint
  reports the expected version. Check the server journal for migration or startup
  errors. Verify browsing, a test upload from a v3 or v4 mobile client, and an
  existing public share on `photos.jmalexan.com`, including loading an actual
  photo or video. A proxy health check alone does not test that.
- Do not assume reverting the image pins downgrades the database schema. If v4
  migrated it and a downgrade is needed, stop Immich and restore the pre-upgrade
  dump into a clean database before starting v3. Preserve the current database
  before restoring and account for any uploads or changes since the backup.

## Immich PostgreSQL 14 → 19

NASA has completed this migration. The instructions below document the original
cutover for recovery reference; do not rerun them on the live PG19 cluster.

Schedule downtime for private Immich and the public gallery. Only the dedicated
Immich database changes; the host PostgreSQL and BookOrbit are unaffected.
Do not merge the upgrade PR until the steps below are ready. An authorized NASA
administrator performs the preflight; deploy through the normal PR workflow.

1. Verify a successful off-site **post-Immich-v4** backup, and check free space
   on `/Data/smb` (`df -h` and `du -sh` on the Immich database directory).
   Allow space for another full cluster, the dump and index rebuilds. If no
   post-v4 backup exists yet, run `sudo systemctl start restic-backups-backblaze.service`
   while PostgreSQL 14 is still running and check the result before continuing.
2. Once PR checks are green and the release can go ahead, stop Immich writers
   and capture a separate pre-upgrade dump. These commands leave Immich stopped
   and PostgreSQL 14 running. If you abandon the preflight before merging, move
   the dump out of the expected path, then restart the Immich server and proxy.
   Take a new dump when rescheduling.

   ```sh
   sudo systemctl stop docker-immich-public-proxy.service docker-immich-server.service
   sudo systemctl start database-backup.service
   sudo bash -euc '
     cd /Data/smb/Internal/Backups/databases
     tmp=$(mktemp .immich-pre-pg19.XXXXXX)
     trap '\''rm -f "$tmp"'\'' EXIT
     install -m 0600 immich.dump "$tmp"
     docker exec -i immich-postgres pg_restore --list < "$tmp" > /dev/null
     mv -T "$tmp" immich-pre-pg19.dump
   '
   ```

3. Merge and watch the deployment and `docker-immich-postgres.service` logs.
   The service refuses to run the migrator without the independent dump. The
   migrator archives the old cluster as `14.bak`, and PostgreSQL must answer a
   query as v19 before dependent units can start. If the manually stopped
   frontend units did not come back, start `docker-immich-public-proxy.service`
   (which starts the Immich server). Check Immich startup and VectorChord index
   rebuilding, browse photos, test an upload, and load media from an existing
   public share. Verify a new database dump and off-site backup under PostgreSQL 19.
4. Switch to the regular digest-pinned PostgreSQL 19 image and update the
   dashboard channel. After verifying the restart and a successful PG19 dump
   and off-site backup, an authorized NASA administrator can remove only
   `/Data/smb/Internal/Services/immich-postgres/14.bak` once rollback is no
   longer needed. Verify `14.bak/PG_VERSION` is `14` and the running server uses
   `/var/lib/postgresql/data/19` first. Keep `immich-pre-pg19.dump` through the
   normal backup retention window. Deletion is not part of deployment.

**Rollback:** A Nix generation rollback alone is not sufficient. The migrator
can drop VectorChord and its indexes on PG14 before it archives that cluster.
Prefer restoring the independent pre-upgrade dump into a clean cluster using
the previous PostgreSQL 14 image and the restore outline above. Stop Immich
writers and preserve the PG19 cluster before restoring; reconcile any writes
made after cutover. Use a corrective PR to restore the old deployment pins before
returning the service to normal operation.

## Robots VM disk

The daily `restic-backups-backblaze` job includes the 64 GiB sparse robots disk
and `backup-metadata.json`, alongside the existing protected data. Immediately
before Restic runs, it creates `rpool/root@restic-robots` and reads only these
files from that immutable snapshot:

- `/.zfs/snapshot/restic-robots/var/lib/microvms/robots/root.img`
- `/.zfs/snapshot/restic-robots/var/lib/microvms/robots/backup-metadata.json`

The guest keeps running: no scheduled shutdown, reboot, or pause. This provides
power-loss consistency, not an application-quiesced backup. Guest memory,
unsaved editor buffers, and writes not yet sent to the disk are not captured;
the guest filesystem and applications recover their journals on restore.
The metadata records capture time, consistency, and the host/guest system and
booted runner paths. Immutable Nix boot assets are rebuilt from the repository;
this backs up the VM's persistent disk, not its running RAM or host Nix store.

Preparation verifies that the disk is actually on the expected ZFS dataset.
A missing disk or failed snapshot fails the backup rather than silently omitting
robots. ExecStopPost removes the temporary snapshot after success or failure.
A marked leftover from a host crash is removed before the next attempt; snapshots
without the backup ownership property are never deleted. The temporary root
snapshot retains changed root-dataset blocks until the backup completes.

The disk contains source, logins, and other private state. It uses the existing
encrypted Restic repository, credentials, daily schedule, and retention policy
(14 daily, 8 weekly, 12 monthly). Restic deduplicates unchanged content; scanning
the raw disk still adds backup time. No backup credential is delivered to robots.

After deployment, verify the first real off-site backup (deployment alone does
not create one):

```sh
nasa-journalctl -u restic-backups-backblaze --since today --no-pager -n 100
```

From an authorized NASA administrator terminal:

```sh
sudo restic-backblaze snapshots --path /.zfs/snapshot/restic-robots/var/lib/microvms/robots/root.img
sudo restic-backblaze ls SNAPSHOT_ID /.zfs/snapshot/restic-robots/var/lib/microvms/robots
```

### Disk restore

Use a specific snapshot ID that contains the disk, rather than an unqualified
`latest`. Stop robots before replacing its disk. Keep the current disk for
rollback, and do not boot the restored identity beside a running original.

1. Restore the disk and metadata to a separate directory. `--sparse` is needed
   to preserve holes rather than allocating the full logical image size:

   ```sh
   sudo restic-backblaze restore SNAPSHOT_ID --sparse --target /var/lib/robots-restore \
     --include /.zfs/snapshot/restic-robots/var/lib/microvms/robots/root.img \
     --include /.zfs/snapshot/restic-robots/var/lib/microvms/robots/backup-metadata.json
   ```

2. Inspect the metadata and provision the matching or compatible declared guest
   configuration. Preserve the host's existing scoped credential files; those
   are delivered again at boot. Do not copy owner credentials into the guest.
3. Stop `microvm@robots.service`. Check the restored **copy** with `e2fsck -p`
   before installing it. Exit status 0 or 1 is acceptable; investigate other
   results. To recover individual files, mount that copy read-only after journal
   recovery instead of replacing the VM disk.
4. Move the original `root.img` aside. Copy the restored image using
   `cp --sparse=always` to a temporary file in `/var/lib/microvms/robots`, set its
   owner/group to those of the original disk and mode `0600`, then rename it to
   `root.img`. Never overwrite a disk still opened by QEMU.
5. Start `microvm@robots.service`, run `robots-health`, and check saved work,
   Nix-store paths, SSH identity, Rex, and application access. The restored disk
   carries its old Tailscale and agent login state; revoke/re-enroll those logins
   deliberately if recovery follows a suspected credential compromise.

`checks.x86_64-linux.robots-backup` uses a disposable ZFS pool and encrypted local
Restic repository to back up a mounted ext4 image, change the live disk, restore
with sparse allocation, recover the filesystem, and verify the earlier file.
It also checks that the VM service is not restarted, missing disks fail closed,
owned stale snapshots are recovered, unrelated snapshots survive, and failed
Restic preparation cleans up the temporary snapshot. This is a restore rehearsal
with test data; the first production off-site backup still needs verification.

References: [OpenZFS snapshots](https://openzfs.github.io/openzfs-docs/Basic%20Concepts/Datasets/Snapshots%20and%20Clones.html),
[Restic sparse restore](https://restic.readthedocs.io/en/stable/050_restore.html).
