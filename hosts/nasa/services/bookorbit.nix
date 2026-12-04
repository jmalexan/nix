{
  config,
  lib,
  pkgs,
  vars,
  ...
}:
let
  docker = "${config.virtualisation.docker.package}/bin/docker";
  network = "bookorbit";
  stateDir = "/Data/smb/Internal/Services/bookorbit";
  publicUrl = "https://bookorbit.${vars.nasa.domain}";
  privateCa = ../../../certs/ca.crt;
in
{
  # BookOrbit owns its application state and the shared book library. Library
  # files use the media group so they remain writable through SMB.
  # The /downloads mount below exposes only BookOrbit's qBittorrent category,
  # rather than granting the Requests workflow access to unrelated torrents.
  # Its Book Dock is nested below that same bind mount because Linux rejects
  # hardlinks between distinct bind mounts even when ZFS backs both paths.
  users.users.bookorbit = {
    uid = 985;
    group = "bookorbit";
    isSystemUser = true;
    extraGroups = [ "media" ];
  };
  users.groups.bookorbit.gid = 985;

  # POSTGRES_PASSWORD, JWT_SECRET, SETUP_BOOTSTRAP_TOKEN, and encryption keys
  # for credentials stored by BookOrbit. This includes a pre-generated
  # BOOK_REQUEST_ENCRYPTION_KEY for the documented but unreleased Requests
  # workflow. Docker reads it without copying plaintext into the Nix store.
  age.secrets.bookorbit-env.file = ../../../secrets/bookorbit-env.age;

  virtualisation.oci-containers.containers = {
    bookorbit-postgres = {
      # BookOrbit 2.2+ ships PostgreSQL 18 with pgvector. Keep this major pinned:
      # changing it requires a dump into a fresh data directory and restore.
      image = "docker.io/pgvector/pgvector:pg18@sha256:38681dc6eaf55308e2a4c6de392d131652dcfac70e1263e35cd9b5ea3fe39782";
      autoStart = true;
      environment = {
        POSTGRES_USER = "bookorbit";
        POSTGRES_DB = "bookorbit";
        PGDATA = "/var/lib/postgresql/data/pgdata";
      };
      environmentFiles = [ config.age.secrets.bookorbit-env.path ];
      volumes = [ "${stateDir}/postgres:/var/lib/postgresql/data" ];
      extraOptions = [
        "--network=${network}"
        "--health-cmd=pg_isready -U bookorbit -d bookorbit"
        "--health-interval=10s"
        "--health-timeout=5s"
        "--health-retries=10"
        "--health-start-period=20s"
      ];
    };

    # Register http://bookorbit-mangabaka:8080 under Metadata > Providers >
    # External after deployment; see docs/bookorbit-metadata.md.
    bookorbit-mangabaka = {
      image = "ghcr.io/bookorbit/mangabaka-provider:0.1.0@sha256:c9471def1965232be7934df81b0e8a4df1b9b471b92e74c378622490c6d34742";
      autoStart = true;
      extraOptions = [
        "--network=${network}"
        "--read-only"
        "--cap-drop=ALL"
        "--security-opt=no-new-privileges:true"
      ];
    };

    bookorbit = {
      # External HTTP metadata providers require BookOrbit 3.6.0+.
      image = "ghcr.io/bookorbit/bookorbit:3.11.0@sha256:4ae50b649a3625a799761bbdf9dfb8fff8e6ea83cb83a09df5f2bcd68b4e243e";
      autoStart = true;
      dependsOn = [ "bookorbit-postgres" ];
      # Eufy already occupies host port 3000; nginx fronts this private port.
      ports = [ "127.0.0.1:3001:3000" ];
      environment = {
        NODE_ENV = "production";
        PORT = "3000";
        POSTGRES_HOST = "bookorbit-postgres";
        POSTGRES_PORT = "5432";
        POSTGRES_USER = "bookorbit";
        POSTGRES_DB = "bookorbit";
        APP_URL = publicUrl;
        CLIENT_URL = publicUrl;
        PUID = "985";
        # Use the shared media group so files finalized into /books remain
        # writable through SMB as well as by BookOrbit.
        PGID = "993";
        # Keep prose and manga as separate BookOrbit libraries while preserving
        # the existing /books path already stored in BookOrbit's database.
        LIBRARY_BROWSE_ROOT = "/";
        BOOK_DOCK_PATH = "/downloads/.book-dock";
        # Trust the private CA that signs the internal nginx certificate so
        # Requests can connect securely to Prowlarr through its HTTPS vhost.
        NODE_EXTRA_CA_CERTS = "/etc/ssl/certs/jmalexan-private-ca.crt";
        NODE_MAX_OLD_SPACE_SIZE = "2048";
        LOG_LEVEL = "info";
      };
      environmentFiles = [ config.age.secrets.bookorbit-env.path ];
      volumes = [
        "${stateDir}/data:/data"
        "/Data/smb/Media/Books:/books"
        "/Data/smb/Media/Manga:/manga"
        "${privateCa}:/etc/ssl/certs/jmalexan-private-ca.crt:ro"
        # Requests creates a short-lived probe here when testing hardlinks, so
        # this dedicated category mount must be writable. The Book Dock lives
        # beneath this same container mount at /downloads/.book-dock.
        "/Data/smb/Torrents/BookOrbit:/downloads"
      ];
      extraOptions = [
        "--network=${network}"
        "--init"
        "--read-only"
        "--tmpfs=/tmp:rw,nosuid,nodev"
        "--cap-drop=ALL"
        "--cap-add=CHOWN"
        "--cap-add=DAC_OVERRIDE"
        "--cap-add=FOWNER"
        "--cap-add=SETGID"
        "--cap-add=SETUID"
        "--security-opt=no-new-privileges:true"
        "--stop-timeout=30"
        "--health-cmd=node -e \"const p=process.env.PORT||3000;fetch('http://127.0.0.1:'+p+'/api/v1/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))\""
        "--health-interval=30s"
        "--health-timeout=5s"
        "--health-retries=3"
        "--health-start-period=20s"
      ];
    };
  };

  systemd.services =
    (lib.genAttrs
      [
        "docker-bookorbit"
        "docker-bookorbit-mangabaka"
        "docker-bookorbit-postgres"
      ]
      (name: {
        after = [
          "bookorbit-network.service"
        ]
        ++ lib.optionals (name == "docker-bookorbit") [
          "bookorbit-library-access.service"
          "bookorbit-db-ready.service"
        ];
        requires = [
          "bookorbit-network.service"
        ]
        ++ lib.optionals (name == "docker-bookorbit") [
          "bookorbit-library-access.service"
          "bookorbit-db-ready.service"
        ];
      })
    )
    // {
      bookorbit-db-ready = {
        description = "Wait for the BookOrbit database";
        after = [ "docker-bookorbit-postgres.service" ];
        requires = [ "docker-bookorbit-postgres.service" ];
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = "6min";
        };
        script = ''
          attempt=0
          until [ "$(${docker} inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' bookorbit-postgres 2>/dev/null)" = healthy ]; do
            attempt=$((attempt + 1))
            if [ "$attempt" -ge 300 ]; then
              echo "Timed out waiting for the BookOrbit database" >&2
              exit 1
            fi
            ${pkgs.coreutils}/bin/sleep 1
          done
        '';
      };

      bookorbit-library-access = {
        description = "Grant BookOrbit access to library and download storage";
        after = [ "zfs-mount.service" ];
        requires = [ "zfs-mount.service" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig.AssertPathIsMountPoint = "/Data/smb";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          # tmpfiles refuses these paths because /Data/smb is user-owned. Keep
          # the current storage contract explicit and safe to reapply at boot.
          ${pkgs.coreutils}/bin/install -d -m 02775 -o bookorbit -g media \
            /Data/smb/Media/Books
          ${pkgs.coreutils}/bin/install -d -m 02775 -o root -g media \
            /Data/smb/Media/Manga
          ${pkgs.coreutils}/bin/install -d -m 02770 -o qbittorrent -g media \
            /Data/smb/Torrents/BookOrbit
          ${pkgs.coreutils}/bin/install -d -m 02770 -o bookorbit -g media \
            /Data/smb/Torrents/BookOrbit/.book-dock

          # BookOrbit runs as UID 985. Defaults make new SMB and qBittorrent
          # content writable without recursively touching existing libraries.
          ${pkgs.acl}/bin/setfacl -m u:985:rwx,d:u:985:rwx \
            /Data/smb/Media/Books \
            /Data/smb/Media/Manga \
            /Data/smb/Torrents/BookOrbit \
            /Data/smb/Torrents/BookOrbit/.book-dock
        '';
      };

      bookorbit-network = {
        description = "BookOrbit private container network";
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
          ${docker} network inspect ${network} >/dev/null 2>&1 || \
            ${docker} network create ${network}
        '';
      };
    };
}
