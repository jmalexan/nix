{
  config,
  lib,
  pkgs,
  pkgs-unstable,
  claude-code-pkg,
  home-manager-stable,
  rex,
  vars,
  gitBrokerEnabled ? false,
  nasaJournalSource ? "/var/log/journal",
  agentWorkSource,
  agentWorkUid,
  ...
}:
let
  # Match the command sent by Git for the clone names accepted by git-robots.
  # Never evaluate the client's command as shell input.
  homeGit = pkgs.writeShellScript "home-git" ''
    set -eu
    request=''${SSH_ORIGINAL_COMMAND:-}
    if [[ $request == hostname ]]; then
      exec ${pkgs.coreutils}/bin/uname -n
    fi
    pattern="^git-upload-pack '(/home/robot/dev/[a-zA-Z0-9_][a-zA-Z0-9_.-]*)'$"
    if [[ $request =~ $pattern ]]; then
      repo=''${BASH_REMATCH[1]}
      if [[ -d $repo && ! -L $repo ]]; then
        exec ${pkgs.git}/bin/git-upload-pack "$repo"
      fi
    fi
    echo 'This key only allows Git reads from robots project clones and hostname.' >&2
    exit 1
  '';
  hostShares = [
    {
      source = nasaJournalSource;
      mountPoint = "/var/log/nasa-journal";
      tag = "nasa-journal";
      proto = "9p";
      readOnly = true;
    }
  ]
  ++ lib.optional (agentWorkSource != null) {
    source = agentWorkSource;
    mountPoint = "/mnt/agent-workspace";
    tag = "agent-workspace";
    proto = "virtiofs";
    readOnly = false;
    cache = "never";
    posixAcl = false;
    # Guest root has the SMB owner's access inside this export.
    extraArgs = [
      "--translate-uid"
      "squash-guest:0:${toString agentWorkUid}:1"
      "--translate-gid"
      "squash-guest:0:100:1"
      "--modcaps=-mknod"
    ];
  };
  agentVars = vars // {
    user = vars.user // {
      name = "robot";
      fullName = "Jmalexan NASA Automation";
      email = "jmalexan-nasa-automation[bot]@users.noreply.github.com";
    };
  };
in
{
  imports = [
    ./persistent-store.nix
    ../../../modules/dev-environment.nix
    (import ../../../modules/rex.nix {
      inherit rex;
      vars = agentVars;
    })
    ../../../modules/trust-private-ca.nix
    ../../../modules/rex-ssh-compat.nix
    home-manager-stable.nixosModules.home-manager
  ];
  microvm = {
    hypervisor = "qemu";
    vcpu = 2;
    # Higher guest ceiling, with unused pages returned to NASA by the balloon
    # driver's free-page reporting. No inflated balloon or scaling controller:
    # the guest sees 8 GiB throughout, while host residency follows page use.
    mem = 8192;
    balloon = true;
    # Repack changed guest closures quickly while preserving the isolated store.
    # See docs/deployments.md for the measured compression/size tradeoff.
    # Honor the builder's configured core limit.
    storeDiskErofsFlags = [
      "-zlz4"
      "--workers=$NIX_BUILD_CORES"
      "-Eztailpacking"
      "-Efragments"
    ];
    shares = hostShares;
    devices = [ ];
    interfaces = [
      {
        type = "tap";
        id = "agenttap0";
        mac = "02:00:00:00:ca:02";
      }
    ];
    volumes = [
      {
        image = "root.img";
        mountPoint = "/";
        size = 65536;
      }
    ];
    writableStoreOverlay = "/nix/.rw-store";
    credentialFiles = {
      agent-github = "/run/credentials/microvm@robots.service/agent-github";
      agent-requester = "/run/credentials/microvm@robots.service/agent-requester";
    }
    // lib.optionalAttrs gitBrokerEnabled {
      agent-git-broker = "/run/credentials/microvm@robots.service/agent-git-broker";
    };
  };
  fileSystems."/var/log/nasa-journal".options = [ "ro" ];
  fileSystems."/mnt/agent-workspace" = lib.mkIf (agentWorkSource != null) {
    options = [
      "nodev"
      "nosuid"
    ];
  };
  # QEMU fw_cfg credentials arrive in PID 1, never in the Nix store.
  boot.initrd.kernelModules = [ "qemu_fw_cfg" ];
  # Concurrent agents and builds share the guest RAM. Give short memory spikes a
  # compressed buffer instead of immediately reclaiming working sets or killing
  # sessions. The compressed contents still consume guest RAM.
  zramSwap = {
    enable = true;
    memoryPercent = 50;
    memoryMax = 2 * 1024 * 1024 * 1024;
  };
  networking.hostName = "robots";
  networking.useDHCP = false;
  systemd.network.enable = true;
  systemd.network.networks."10-agent" = {
    matchConfig.MACAddress = "02:00:00:00:ca:02";
    address = [ "10.200.201.2/30" ];
    routes = [ { Gateway = "10.200.201.1"; } ];
    networkConfig = {
      IPv6AcceptRA = false;
      LinkLocalAddressing = "no";
    };
  };
  networking.nameservers = [ "10.0.1.20" ];
  networking.search = [ vars.nasa.domain ];
  time.timeZone = vars.timeZone;
  services.timesyncd.enable = true;
  services.tailscale = {
    enable = true;
    extraSetFlags = [
      "--accept-routes=false"
      "--accept-dns=false"
      "--ssh=false"
    ];
  };
  # Enrollment is complete. Reuse root-owned persistent node state, and fail
  # readiness rather than silently enrolling a replacement under another identity.
  systemd.services.agent-tailscale-ready = {
    requires = [
      "tailscaled.service"
      "tailscaled-set.service"
    ];
    after = [
      "tailscaled.service"
      "tailscaled-set.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 150;
    };
    script = ''
      set -o pipefail
      for _attempt in $(seq 1 60); do
        if ${lib.getExe config.services.tailscale.package} status --json |
          ${pkgs.jq}/bin/jq -e '.BackendState == "Running" and ((.Self.Tags // []) | index("tag:agent") != null)' >/dev/null; then
          exit 0
        fi
        sleep 2
      done
      echo 'robots has no running tag:agent identity; restore its node state or enroll with a fresh tagged key through authorized recovery' >&2
      exit 1
    '';
  };
  # Public key already trusted by the owner's setup environment. The approval
  # client uses HostKeyAlias=10.0.1.10 with strict verification on gate port 2222.
  programs.ssh.knownHosts.nasa = {
    hostNames = [ "10.0.1.10" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII8xM12gVZXzdvRDHwXwP9kIxj5fecxG5gU39rSTxUXr";
  };
  services.openssh = {
    enable = true;
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AllowUsers = [ "robot" ];
      AllowAgentForwarding = false;
    };
  };
  # Only NASA's reverse proxy can reach the preview router on the TAP.
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -s 10.200.201.1 -p tcp --dport 8099 -j nixos-fw-accept
  '';
  systemd.services.robot-preview-router = {
    description = "Private WIP preview router (no remote lifecycle API)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "agent-github-identity.service" ];
    after = [
      "network.target"
      "agent-github-identity.service"
    ];
    serviceConfig = {
      User = "robot";
      Group = "users";
      ExecStart = "${(import ../../../tools/previews { inherit pkgs; }).package}/bin/preview router";
      Restart = "on-failure";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ "/home/robot/.local/share" ];
      MemoryMax = "256M";
    };
  };
  systemd.user.slices.robot-previews.sliceConfig = {
    MemoryMax = "2G";
    CPUQuota = "150%";
    TasksMax = 512;
  };
  systemd.user.services.robot-preview-cleanup = {
    description = "Remove expired previews and disposable data";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${(import ../../../tools/previews { inherit pkgs; }).package}/bin/preview cleanup";
    };
  };
  systemd.user.timers.robot-preview-cleanup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5m";
      OnUnitActiveSec = "5m";
    };
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];
  users.users.robot = {
    isNormalUser = true;
    uid = agentWorkUid;
    shell = pkgs.fish;
    extraGroups = [ "systemd-journal" ];
    openssh.authorizedKeys.keys = import ../../../users/authorized-keys.nix ++ [
      ''from="100.77.194.62",restrict,command="${homeGit}" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL7zRypF8PuTmVcdl1Gi+uLdrKpUk4IaF9zjPXIDRdDK jmalexan@home''
    ];
  };
  security.sudo.enable = false;
  programs.nix-ld.enable = true;
  nix.settings = {
    trusted-users = lib.mkForce [ "root" ];
    max-jobs = 1;
    cores = 2;
    auto-optimise-store = false;
    # Leave headroom for builds and working files on the shared 64 GiB root disk.
    min-free = 8 * 1024 * 1024 * 1024;
    max-free = 16 * 1024 * 1024 * 1024;
  };
  environment.systemPackages = [
    # Common agent shell tools, available outside project dev shells.
    pkgs.python3
    pkgs.jq
    pkgs.ripgrep
    pkgs.fd
    pkgs.file
    pkgs.shellcheck
    pkgs.zip
    pkgs.unzip
    (import ./engram.nix { inherit pkgs; })
    pkgs-unstable.pi-coding-agent
    pkgs-unstable.nodejs # Pi invokes npm to install and update packages.
    pkgs-unstable.codex
    claude-code-pkg
    # robots is the sandbox. Keep these defaults guest-only and leave user
    # config/auth files alone. Explicit CLI options can select stricter modes.
    (lib.hiPrio (
      pkgs.writeShellScriptBin "codex" ''
        exec ${pkgs-unstable.codex}/bin/codex \
          -c 'sandbox_mode="danger-full-access"' \
          -c 'approval_policy="never"' "$@"
      ''
    ))
    (lib.hiPrio (
      pkgs.writeShellScriptBin "claude" ''
        exec ${claude-code-pkg}/bin/claude \
          --permission-mode bypassPermissions "$@"
      ''
    ))
    (pkgs.writeShellScriptBin "nasa-journalctl" ''
      exec ${pkgs.systemd}/bin/journalctl --directory=/var/log/nasa-journal "$@"
    '')
    (import ../../../tools/previews { inherit pkgs; }).package
    (import ../../../tools/github-bot.nix { inherit pkgs; })
    (import ../../../apps/microapps { inherit pkgs; }).access
    (pkgs.writeShellScriptBin "robot-guide" ''
      exec ${pkgs.coreutils}/bin/cat /etc/robot/systems.md
    '')
  ]
  ++ lib.optional gitBrokerEnabled (import ../../../apps/git-broker { inherit pkgs; }).client;
  environment.variables.NASA_APPROVAL_REQUESTER_FILE = "/home/robot/.local/share/nasa-access/requester";
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    extraSpecialArgs.vars = agentVars;
    users.robot = {
      imports = [ ../../../home/linux.nix ];
      home.file.".codex/AGENTS.md".source = ./context/AGENTS.md;
      home.file.".claude/CLAUDE.md".source = ./context/AGENTS.md;
      home.file.".pi/agent/AGENTS.md".source = ./context/AGENTS.md;
      home.file."dev/README.md".text =
        "# Workspace\n\nRun `robot-guide` for tools, systems, and repository access.\n";
    };
  };
  environment.etc = {
    "robot/AGENTS.md".source = ./context/AGENTS.md;
    "robot/systems.md".source = ./context/systems.md;
    "robot/repositories.json".source =
      if gitBrokerEnabled then
        pkgs.writeText "robot-repositories.json" (
          builtins.toJSON (
            (builtins.fromJSON (builtins.readFile ./context/repositories.json))
            // {
              planned_access_methods = { };
              access_methods.git-broker = {
                discovery = "git-broker repositories";
                endpoint = "https://git-broker.${vars.nasa.domain}";
                operations = [
                  "clone"
                  "fetch"
                  "push"
                  "review"
                ];
                write_policy = "Owner robot/* pushes and same-repository reviews without phone approval; allowlisted collaborator branch pushes require exact phone approval; default branches protected";
                default_delivery = "follow-user-request";
              };
            }
          )
        )
      else
        ./context/repositories.json;
  };
  systemd.services.agent-github-identity = {
    description = "Install the repository-scoped GitHub App identity";
    wantedBy = [ "multi-user.target" ];
    before = [ "sshd.service" ];
    after = [ "systemd-user-sessions.service" ];
    serviceConfig = {
      Type = "oneshot";
      # Write only as the recipient user: user-controlled home paths must
      # never become a privileged file-write path on subsequent boots.
      User = "robot";
      Group = "users";
      ImportCredential = [
        "agent-github"
        "agent-requester"
      ]
      ++ lib.optional gitBrokerEnabled "agent-git-broker";
      RemainAfterExit = true;
      UMask = "0077";
    };
    script = ''
      install -d -m 0700 /home/robot/.local/share/nasa-access
      install -m 0600 "$CREDENTIALS_DIRECTORY/agent-requester" /home/robot/.local/share/nasa-access/requester
      install -d -m 0700 /home/robot/.local/share/nasa-github-app
      install -m 0600 "$CREDENTIALS_DIRECTORY/agent-github" /home/robot/.local/share/nasa-github-app/private-key.pem
      printf '%s\n' '{"app_id":"5637230"}' > /home/robot/.local/share/nasa-github-app/config.json
    ''
    + lib.optionalString gitBrokerEnabled ''
      install -d -m 0700 /home/robot/.local/share/git-broker
      install -m 0600 "$CREDENTIALS_DIRECTORY/agent-git-broker" /home/robot/.local/share/git-broker/token
    '';
  };
  systemd.services.agent-ready = {
    description = "Report guest readiness and public SSH host key";
    unitConfig.RequiresMountsFor = lib.optional (agentWorkSource != null) "/mnt/agent-workspace";
    wantedBy = [ "multi-user.target" ];
    requires = [
      "agent-github-identity.service"
      "sshd.service"
      "agent-tailscale-ready.service"
    ];
    after = config.systemd.services.agent-ready.requires;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${lib.getExe config.services.rex.package} version >/dev/null
      ${lib.optionalString (agentWorkSource != null) ''
        ${pkgs.util-linux}/bin/runuser -u robot -- ${pkgs.writeShellScript "agent-workspace-probe" ''
          set -eu
          probe=$(${pkgs.coreutils}/bin/mktemp /mnt/agent-workspace/.robots-health.XXXXXXXX)
          trap '${pkgs.coreutils}/bin/rm -f -- "$probe"' EXIT
          printf "robots\n" > "$probe"
          test "$(${pkgs.coreutils}/bin/cat "$probe")" = robots
        ''}
      ''}
      printf 'ROBOTS_SSH_HOST_KEY %s\n' "$(cat /etc/ssh/ssh_host_ed25519_key.pub)" > /dev/ttyS0
      printf 'ROBOTS_READY\n' > /dev/ttyS0
    '';
  };
  assertions = [
    {
      assertion =
        builtins.length config.microvm.shares == builtins.length hostShares
        && lib.all lib.id (
          lib.zipListsWith (
            expected: actual: builtins.intersectAttrs expected actual == expected
          ) hostShares config.microvm.shares
        );
      message = "Agent VM shares must match the read-only NASA journal and the configured Agent Workspace folder.";
    }
    {
      assertion = !(builtins.elem "wheel" config.users.users.robot.extraGroups);
      message = "Agent must not have sudo privileges.";
    }
    {
      assertion = config.nix.settings.trusted-users == [ "root" ];
      message = "Agent must not control the Nix daemon.";
    }
  ];
  system.stateVersion = "26.05";
}
