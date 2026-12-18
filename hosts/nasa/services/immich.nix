{
  lib,
  config,
  pkgs,
  ...
}:
let
  # Immich's two application images move together and are pinned to an exact
  # patch release — NOT a floating major or `release` tag. Under oci-containers a
  # floating tag never changes the systemd unit, so it would neither auto-update
  # nor stay reproducible. Bump both in lockstep (the server and machine-learning
  # image versions must match). See docs/nasa-recovery.md before major upgrades.
  mediaLocation = "/Data/smb/Internal/Services/immich"; # UPLOAD_LOCATION
  dbDataLocation = "/Data/smb/Internal/Services/immich-postgres"; # DB_DATA_LOCATION
  dbUpgradeDump = "/Data/smb/Internal/Backups/databases/immich-pre-pg19.dump";
  modelCache = "/Data/smb/Internal/Services/immich-model-cache"; # ML model-cache
  serverCache = "/var/cache/immich"; # Re-downloadable server cache, separate from ML

  docker = "${config.virtualisation.docker.package}/bin/docker";

  # Keep the database/cache network inaccessible to the public-facing proxy.
  # immich-server is the only container attached to both networks.
  backendNetwork = "immich";
  publicNetwork = "immich-public-edge";
in
{
  # Pin UID/GID so file ownership stays consistent across rebuilds and
  # migrations. The nixpkgs module used to create this user; we still declare it
  # so the immich-server container can run as this UID (below) and the `immich`
  # group referenced in modules/common.nix resolves.
  users.users.immich = {
    uid = 998;
    group = "immich";
    isSystemUser = true;
  };
  users.groups.immich.gid = 998;
  systemd.tmpfiles.rules = [ "d ${serverCache} 0750 immich immich -" ];

  # Shared by the server and postgres containers. The plaintext must contain
  # both `DB_PASSWORD=<value>` and `POSTGRES_PASSWORD=<value>` (same value under
  # both names) so a single file serves both containers.
  age.secrets.immich-db-password.file = ../../../secrets/immich-db-password.age;

  # ── Container network ──────────────────────────────────────────────────────
  # oci-containers doesn't manage docker networks, but the containers must
  # resolve each other by name (DB_HOSTNAME=immich-postgres, REDIS_HOSTNAME=
  # immich-redis). A second bridge contains only immich-server and the read-only
  # public share proxy, so compromising the proxy does not provide network
  # access to Postgres, Redis, or machine learning.
  #
  # Docker and the OCI backend are configured once in containers.nix.

  virtualisation.oci-containers.containers = {
    # The official migrator keeps the same volume and moves the old cluster to
    # 14.bak. Leave it and the independent pre-upgrade dump in place until the
    # follow-up verification and image cleanup (see docs/nasa-recovery.md).
    immich-postgres = {
      image = "ghcr.io/immich-app/postgres:19-vectorchord1.5.0-upgrade@sha256:03b67618e02a099912e96f000ba67774100c86f3c44e84db45bab538fb8dc7e4";
      autoStart = true;
      environment = {
        POSTGRES_USER = "postgres";
        POSTGRES_DB = "immich";
        POSTGRES_INITDB_ARGS = "--data-checksums";
        PGDATA = "/var/lib/postgresql/data/19";
      };
      environmentFiles = [ config.age.secrets.immich-db-password.path ];
      volumes = [ "${dbDataLocation}:/var/lib/postgresql/data" ];
      extraOptions = [
        "--network=${backendNetwork}"
        "--shm-size=128m"
      ];
    };

    immich-redis = {
      image = "docker.io/valkey/valkey:9@sha256:1789cb9924bde095461d6d1f4543deefa5929aaff7808a86f4b8f0f275a60b91";
      autoStart = true;
      extraOptions = [ "--network=${backendNetwork}" ];
    };

    immich-machine-learning = {
      image = "ghcr.io/immich-app/immich-machine-learning:v4.0.0@sha256:bf48002b2d1a0e0a63fd4c9d9f43e554fc92c3f488bcf11952f3efe33fb5ca87";
      autoStart = true;
      environment.MACHINE_LEARNING_MODEL_REVISION = "v2";
      volumes = [ "${modelCache}:/cache" ];
      extraOptions = [ "--network=${backendNetwork}" ];
    };

    immich-server = {
      image = "ghcr.io/immich-app/immich-server:v4.0.0@sha256:88829492f94adbfd74200408039fb0be870ebeff1c374976a55a8bfdc7f90ed0";
      autoStart = true;
      dependsOn = [
        "immich-postgres"
        "immich-redis"
      ];
      # nginx (immich.nasa.jmalexan.com) fronts this, so bind to loopback only —
      # no LAN firewall port needed (the old module's openFirewall is dropped).
      ports = [ "127.0.0.1:2283:2283" ];
      volumes = [
        "${mediaLocation}:/data"
        "${serverCache}:/cache"
        "/etc/localtime:/etc/localtime:ro"
      ];
      environment = {
        DB_HOSTNAME = "immich-postgres";
        DB_USERNAME = "postgres";
        DB_DATABASE_NAME = "immich";
        REDIS_HOSTNAME = "immich-redis";
        TZ = "America/New_York";
      };
      environmentFiles = [ config.age.secrets.immich-db-password.path ];
      # Run as the pinned immich UID so newly written media keeps `immich`
      # ownership on ZFS (matching the existing files). Upstream runs the server
      # as root; if it refuses to start as non-root, drop this option and
      # one-time `chown -R immich:immich` the media dir instead.
      extraOptions = [
        "--network=${backendNetwork}"
        "--user=998:998"
      ];
    };

    # Read-only public gallery frontend. It deliberately receives no API key,
    # volumes, Docker socket, host networking, or access to the backend network.
    # Smoke-test an existing public share after Immich API upgrades; the proxy
    # health endpoint alone does not exercise album and asset requests.
    immich-public-proxy = {
      image = "docker.io/alangrainger/immich-public-proxy:4.2.0@sha256:ebf84972652c4cf5a7ef7d2359db35ddca46a5cf17714975abf5a8674b05935d";
      autoStart = true;
      dependsOn = [ "immich-server" ];
      # Port 3000 on the host is already used by eufy-security-ws. Keep the
      # proxy's native container port while assigning it a private host port.
      ports = [ "127.0.0.1:2284:3000" ];
      environment = {
        IMMICH_URL = "http://immich-server:2283";
        PUBLIC_BASE_URL = "https://photos.jmalexan.com";
      };
      extraOptions = [
        "--network=${publicNetwork}"
        "--cap-drop=ALL"
        "--security-opt=no-new-privileges:true"
        "--read-only"
        "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=64m"
        "--pids-limit=256"
        "--health-cmd=curl -fsS http://127.0.0.1:3000/share/healthcheck"
        "--health-interval=30s"
        "--health-timeout=5s"
        "--health-retries=3"
        "--health-start-period=10s"
      ];
    };
  };

  systemd.services =
    # Backend containers come up only after both bridges exist.
    (lib.genAttrs
      (map (n: "docker-${n}") [
        "immich-redis"
        "immich-machine-learning"
        "immich-server"
      ])
      (
        unit:
        {
          after = [ "immich-network.service" ];
          requires = [ "immich-network.service" ];
        }
        // lib.optionalAttrs (unit == "docker-immich-server") {
          partOf = [ "docker-immich-postgres.service" ];
          # Docker accepts only one network at container creation. Attach the
          # server to the public-edge bridge after every start. ExecStartPost can
          # race `docker run` before it has created the container, so wait for the
          # container to exist before inspecting or connecting it. On an image
          # update, docker run may spend several minutes pulling layers first.
          postStart = ''
            deadline=$(( $(${pkgs.coreutils}/bin/date +%s) + 900 ))
            until ${docker} container inspect immich-server >/dev/null 2>&1; do
              if [ "$(${pkgs.coreutils}/bin/date +%s)" -ge "$deadline" ]; then
                echo "Timed out waiting 15 minutes for the immich-server container" >&2
                exit 1
              fi
              ${pkgs.coreutils}/bin/sleep 1
            done

            if ! ${docker} network inspect ${publicNetwork} \
              --format '{{range .Containers}}{{println .Name}}{{end}}' \
              | ${pkgs.gnugrep}/bin/grep -Fxq immich-server; then
              ${docker} network connect ${publicNetwork} immich-server
            fi
          '';
        }
      )
    )
    // {
      # The upgrade must not start against an unmounted or empty database path.
      docker-immich-postgres = {
        after = [ "immich-network.service" ];
        requires = [ "immich-network.service" ];
        unitConfig.AssertPathIsMountPoint = "/Data/smb";
        serviceConfig.TimeoutStartSec = lib.mkForce "30min";
        preStart = ''
          if [ -f ${dbDataLocation}/19/PG_VERSION ] && [ "$(<${dbDataLocation}/19/PG_VERSION)" = 19 ]; then
            exit 0
          fi
          if ! { [ -f ${dbDataLocation}/PG_VERSION ] && [ "$(<${dbDataLocation}/PG_VERSION)" = 14 ]; } &&
             ! { [ -f ${dbDataLocation}/14/PG_VERSION ] && [ "$(<${dbDataLocation}/14/PG_VERSION)" = 14 ]; }; then
            echo 'No existing Immich PostgreSQL 14 or 19 cluster; refusing to initialize a blank database' >&2
            exit 1
          fi
          if [ ! -s ${dbUpgradeDump} ]; then
            echo 'Missing pre-upgrade Immich dump; follow docs/nasa-recovery.md before starting the PostgreSQL 19 migrator' >&2
            exit 1
          fi
        '';
        # pg_upgrade uses a private Unix socket. Wait for the final PG19
        # server to accept a query over TCP before starting Immich or backups.
        postStart = ''
          while ! version="$(${docker} exec immich-postgres sh -ec '
            PGPASSWORD="$POSTGRES_PASSWORD" PGCONNECT_TIMEOUT=2 psql -XAtq \
              -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SHOW server_version_num"
          ' 2>/dev/null)" || [[ "$version" != 19???? ]]; do
            ${pkgs.coreutils}/bin/sleep 2
          done
        '';
      };

      docker-immich-public-proxy = {
        partOf = [ "docker-immich-server.service" ];
        after = [
          "immich-network.service"
          "docker-immich-server.service"
        ];
        requires = [
          "immich-network.service"
          "docker-immich-server.service"
        ];
      };

      immich-network = {
        description = "Immich private container networks";
        after = [
          "docker.service"
          "docker.socket"
        ];
        requires = [ "docker.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          ${docker} network inspect ${backendNetwork} >/dev/null 2>&1 || \
            ${docker} network create ${backendNetwork}
          ${docker} network inspect ${publicNetwork} >/dev/null 2>&1 || \
            ${docker} network create ${publicNetwork}
        '';
      };
    };
}
