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
    # Reuse the PG19 cluster created by the migrator on the existing volume.
    immich-postgres = {
      image = "ghcr.io/immich-app/postgres:19-vectorchord1.5.0-pgvector0.8.7@sha256:a1c18549fff597b92a7b7dbe25aac3f0a284195b2ca49d89a5fb15a1a226e0c3";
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
      image = "docker.io/valkey/valkey:9@sha256:4f4df4329a2987d49cc51196136f523cbba2f8bd331cca23a7d85ca058e2d28d";
      autoStart = true;
      extraOptions = [ "--network=${backendNetwork}" ];
    };

    immich-machine-learning = {
      image = "ghcr.io/immich-app/immich-machine-learning:v4.0.1@sha256:0d8d2f2fcb6da353f4b1ed033300f96748b4a22153bea0d7c47f95053637ccc5";
      autoStart = true;
      environment.MACHINE_LEARNING_MODEL_REVISION = "v2";
      volumes = [ "${modelCache}:/cache" ];
      extraOptions = [ "--network=${backendNetwork}" ];
    };

    immich-server = {
      image = "ghcr.io/immich-app/immich-server:v4.0.1@sha256:f77527b0defb6cb2a031913d654664096258383d80888cae77c15661b9593907";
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
      image = "docker.io/alangrainger/immich-public-proxy:4.3.1@sha256:65b6fdf780179b69cd0147dd195974bf6715914ac8518fe5b848293be31026da";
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
      # Don't silently initialize a new database if storage is missing.
      docker-immich-postgres = {
        after = [ "immich-network.service" ];
        requires = [ "immich-network.service" ];
        unitConfig.AssertPathIsMountPoint = "/Data/smb";
        serviceConfig.TimeoutStartSec = lib.mkForce "30min";
        preStart = ''
          if [ ! -f ${dbDataLocation}/19/PG_VERSION ] || [ "$(<${dbDataLocation}/19/PG_VERSION)" != 19 ]; then
            echo 'No existing Immich PostgreSQL 19 cluster; refusing to initialize a blank database' >&2
            exit 1
          fi
        '';
        # Wait for PG19 to accept a query before starting Immich or backups.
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
