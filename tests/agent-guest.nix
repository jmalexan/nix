{
  pkgs,
  nixpkgs,
  microvm,
  specialArgs,
}:
let
  fixtureTarget = pkgs.writeText "boot-generation-target" "retained boot package\n";
  fixtureLink = pkgs.runCommand "boot-generation-link" { } ''
    ln -s ${fixtureTarget} "$out"
  '';
  makeGuest =
    withFixture:
    import "${nixpkgs}/nixos/lib/eval-config.nix" {
      system = "x86_64-linux";
      specialArgs = specialArgs // {
        gitBrokerEnabled = true;
        nasaJournalSource = "nasa-journal";
        agentWorkSource = null;
        agentWorkUid = 1000;
      };
      modules = [
        microvm.nixosModules.microvm
        ../hosts/nasa/vms/agent-guest.nix
        ({ config, lib, ... }: {
          imports = [ ../modules/git-broker.nix ];
          system.extraDependencies = lib.optional withFixture fixtureLink;
          services.gitBroker = {
            enable = true;
            repositories.project = {
              github = "owner/project";
              write_prefixes = [ "robot/" ];
            };
            clientTokenFile = toString (
              pkgs.writeText "test-broker-client" (lib.concatStrings (lib.replicate 64 "c"))
            );
            upstreamTokenFile = toString (
              pkgs.writeText "test-broker-upstream" (lib.concatStrings (lib.replicate 64 "u"))
            );
            approvalTokenFile = toString (
              pkgs.writeText "test-broker-approval" (lib.concatStrings (lib.replicate 64 "a"))
            );
          };
          microvm = {
            cpu = "max";
            mem = lib.mkForce 1024;
            qemu.package = pkgs.qemu;
            interfaces = lib.mkForce [ ];
            volumes = lib.mkForce [
              {
                image = "root.img";
                mountPoint = "/";
                size = 16384;
              }
            ];
            credentialFiles = lib.mkForce {
              agent-git-broker = pkgs.writeText "fake-broker-client" "test-only-broker-client";
              agent-requester = pkgs.writeText "fake-requester" "test-only-requester";
              agent-github = pkgs.writeText "fake-github-key" "test-only-github-key";
            };
          };
          services.journald.extraConfig = "ForwardToConsole=yes";
          boot.kernelParams = [
            "systemd.log_target=console"
            "systemd.show_status=yes"
          ];
          # Run the real daemon/settings unit to catch unsupported flags. With no
          # guest network interfaces or auth key, no enrollment/network is involved.
          systemd.services.agent-tailscale-ready.enable = false;
          systemd.services.agent-ready.enable = false;
          systemd.services.agent-boot-test = {
            wantedBy = [ "multi-user.target" ];
            unitConfig.RequiresMountsFor = [ "/var/log/nasa-journal" ];
            unitConfig.OnFailure = "poweroff.target";
            requires = [
              "agent-github-identity.service"
              "nix-daemon.service"
              "sshd.service"
              "tailscaled-set.service"
              "dev-zram0.swap"
            ];
            after = [
              "git-broker.service"
              "agent-github-identity.service"
              "nix-daemon.service"
              "sshd.service"
              "tailscaled-set.service"
              "dev-zram0.swap"
            ];
            serviceConfig = {
              Type = "oneshot";
            };
            path = [
              pkgs.nix
              pkgs.util-linux
              pkgs.coreutils
              pkgs.diffutils
              pkgs.openssh
              config.services.rex.package
              pkgs.kmod
              pkgs.curl
              pkgs.iproute2
            ];
            script = ''
              set -x
              # Exercise the real preview ingress rule using a disposable NASA
              # peer. The fixture otherwise has no network interfaces.
              ip netns add preview-peer
              ip link add preview0 type veth peer name preview-peer0
              ip link set preview-peer0 netns preview-peer
              ip addr add 10.200.201.2/30 dev preview0
              ip link set preview0 up
              ip -n preview-peer addr add 10.200.201.1/30 dev preview-peer0
              ip -n preview-peer link set preview-peer0 up
              systemctl reset-failed robot-preview-router.service
              systemctl restart robot-preview-router.service
              test "$(ip netns exec preview-peer curl --noproxy '*' --silent --retry 10 --retry-connrefused --retry-delay 1 --max-time 2 -o /dev/null -w '%{http_code}' -H 'Host: unknown.preview.nasa.jmalexan.com' http://10.200.201.2:8099/)" = 404
              ip -n preview-peer addr add 10.200.201.9/32 dev preview-peer0
              ip route add 10.200.201.9/32 dev preview0
              if ip netns exec preview-peer curl --noproxy '*' --silent --interface 10.200.201.9 --max-time 2 http://10.200.201.2:8099/; then
                echo 'Preview router admitted a source other than NASA' >&2
                exit 1
              fi
              systemctl stop robot-preview-router.service
              ip route del 10.200.201.9/32 dev preview0
              ip link del preview0
              ip netns del preview-peer
              systemctl is-active --quiet agent-persist-nix-store.service
              test "$(findmnt -n -o OPTIONS /nix/store | tail -1 | cut -d, -f1)" = ro
              systemctl is-active --quiet git-broker.service || {
                journalctl -u git-broker.service -n 50 --no-pager -o cat
                exit 1
              }
              curl --fail --silent --retry 30 --retry-connrefused --retry-delay 1 --max-time 2 http://127.0.0.1:${toString config.services.gitBroker.port}/health | grep -F '"status":"ok"'
              cmp /home/robot/.codex/AGENTS.md /etc/robot/AGENTS.md
              cmp /home/robot/.claude/CLAUDE.md /etc/robot/AGENTS.md
              cmp /home/robot/.pi/agent/AGENTS.md /etc/robot/AGENTS.md
              /run/current-system/sw/bin/engram version
              /run/current-system/sw/bin/pi --version
              /run/current-system/sw/bin/npm --version
              # Check the guest PATH as robot, without a project dev shell or
              # the boot test service's own tool dependencies.
              runuser -u robot -- env PATH=/run/current-system/sw/bin ${pkgs.runtimeShell} -ec '
                for tool in python3 jq rg fd file shellcheck zip unzip; do
                  command -v "$tool"
                done
                set -o pipefail
                python3 -c "import json; print(json.dumps(dict(ok=True)))" | jq -e ".ok == true"
              '
              test -s /etc/robot/systems.md
              test -s /etc/robot/repositories.json
              test -d /home/robot/dev
              # Check negotiation with the real QEMU device. Virtio exposes
              # negotiated feature bits least-significant first; bit 5 is
              # VIRTIO_BALLOON_F_REPORTING (free-page reporting).
              modprobe virtio_balloon
              balloon_reporting=false
              for _attempt in $(seq 1 50); do
                for device in /sys/bus/virtio/drivers/virtio_balloon/virtio*; do
                  if test -r "$device/features" && test "$(cut -c 6 "$device/features")" = 1; then
                    balloon_reporting=true
                  fi
                done
                if "$balloon_reporting"; then break; fi
                sleep 0.1
              done
              "$balloon_reporting"
              # Check the real device on both boots, not just the Nix option.
              test "$(cat /sys/block/zram0/disksize)" -gt 0
              swapon --show=NAME --noheadings | grep -Fx /dev/zram0
              test ! -e /run/credentials/@system/agent-tailscale
              systemctl is-active --quiet tailscaled.service
              test "$(systemctl show tailscaled-set.service -p Result --value)" = success
              ssh-keygen -F 10.0.1.10 -f /etc/ssh/ssh_known_hosts | grep -F 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII8xM12gVZXzdvRDHwXwP9kIxj5fecxG5gU39rSTxUXr'
              test "$(cat /home/robot/.local/share/git-broker/token)" = test-only-broker-client
              test "$(stat -c '%a:%U' /home/robot/.local/share/git-broker/token)" = 600:robot
              runuser -u robot -- /run/current-system/sw/bin/git-broker --help >/dev/null
              runuser -u robot -- /run/current-system/sw/bin/nasa-approved-access --dry-run --reason 'Packaged access client check' -- true | grep -F 'nasa-automation'
              test "$(cat /home/robot/.local/share/nasa-github-app/private-key.pem)" = test-only-github-key
              test "$(stat -c '%a:%U' /home/robot/.local/share/nasa-github-app/private-key.pem)" = 600:robot
              test "$(id -nG robot)" = "users systemd-journal"
              runuser -u robot -- /run/current-system/sw/bin/nasa-journalctl -u fixture.service --no-pager -o cat | grep -Fx NASA_JOURNAL_FIXTURE
              if touch /var/log/nasa-journal/guest-write; then exit 1; fi
              # Even guest root cannot make QEMU's read-only export writable.
              mount -o remount,rw /var/log/nasa-journal || true
              if touch /var/log/nasa-journal/guest-write; then exit 1; fi
              mount -o remount,ro /var/log/nasa-journal
              test ! -e /run/wrappers/bin/sudo
              sshd -T -f /etc/ssh/sshd_config > /run/test-sshd-config
              grep -i '^AllowAgentForwarding no$' /run/test-sshd-config
              # SSH must work without a system Rex server or Serve unit.
              for unit in rex.service rex-login-server.service rex-tailscale-serve.service; do
                test "$(systemctl show "$unit" -p LoadState --value)" = not-found
              done
              # A disposable SSH client on loopback exercises the same ssh://
              # path without a real tailnet or an owner credential.
              install -d -m 0700 /root/.ssh
              ssh-keygen -q -t ed25519 -N "" -f /run/rex-test-client
              install -d -o robot -g users -m 0700 /home/robot/.ssh
              install -o robot -g users -m 0600 /run/rex-test-client.pub /home/robot/.ssh/authorized_keys
              printf '127.0.0.1 %s\n' "$(cat /etc/ssh/ssh_host_ed25519_key.pub)" > /root/.ssh/known_hosts
              printf '%s\n' 'Host 127.0.0.1' '  IdentityFile /run/rex-test-client' '  IdentitiesOnly yes' '  BatchMode yes' '  StrictHostKeyChecking yes' > /root/.ssh/config
              ssh robot@127.0.0.1 rex version
              ssh robot@127.0.0.1 tmux -V
              # An interactive SSH PTY must reach fish without auto-attaching tmux.
              shell_output=$(TERM=xterm-256color timeout 15 ssh -tt robot@127.0.0.1 \
                'fish -ilc "echo PLAIN_SSH_SHELL"' </dev/null)
              printf '%s\n' "$shell_output" | tr -d '\r' | grep -Fx PLAIN_SSH_SHELL
              test "$(loginctl show-user robot -p Linger --value)" = yes
              rex_ssh=ssh://robot@127.0.0.1
              rex_session=$(rex -S "$rex_ssh" new ssh-reconnect --shell=none -- sleep 60)
              # Reconnect with a fresh client, then check that SSH reached a
              # personal Unix socket and did not fall back to the local client.
              ssh robot@127.0.0.1 rex server status --json | grep -F '"endpoint": "unix:///run/user/1000/rex/server.sock"'
              rex -S "$rex_ssh" ls --json | grep -F ssh-reconnect
              rex -S "$rex_ssh" kill "$rex_session"
              rm -f /home/robot/.ssh/authorized_keys /run/rex-test-client /run/rex-test-client.pub
              test ! -e /home/robot/.ssh/id_ed25519
              test ! -e /home/robot/.config/gh/hosts.yml
              ${lib.optionalString withFixture ''
                test -L ${fixtureLink}
                nix-store --verify-path ${fixtureLink} ${fixtureTarget}
                runuser -u robot -- nix eval --raw --impure --expr                 'builtins.toFile "retained-boot-reference" (builtins.storePath "${fixtureLink}")' > /home/robot/boot-reference-path
                runuser -u robot -- nix-store --add-root /home/robot/boot-reference --realise "$(cat /home/robot/boot-reference-path)"
                printf '%s\n' ${fixtureLink} > /home/robot/previous-boot-fixture
              ''}
              ${lib.optionalString (!withFixture) ''
                fixture=$(cat /home/robot/previous-boot-fixture)
                test ! -e "/nix/.ro-store/$(basename "$fixture")"
                test -L "$fixture"
                grep -Fx 'retained boot package' "$fixture"
                nix-store --verify-path "$fixture" "$(cat /home/robot/boot-reference-path)"
                test -L /home/robot/boot-reference
              ''}
              if test -f /home/robot/persisted-store-path; then
                runuser -u robot -- nix-store --verify-path "$(cat /home/robot/persisted-store-path)"
                test -s /etc/ssh/ssh_host_ed25519_key
                test "$(sha256sum /etc/ssh/ssh_host_ed25519_key)" = "$(cat /home/robot/host-key-hash)"
                echo AGENT_TEST_SECOND_BOOT_OK > /dev/ttyS0
              else
                runuser -u robot -- ${pkgs.runtimeShell} -c 'echo agent-owned-test > /home/robot/source; nix-store --add /home/robot/source > /home/robot/persisted-store-path'
                sha256sum /etc/ssh/ssh_host_ed25519_key > /home/robot/host-key-hash
                echo AGENT_TEST_FIRST_BOOT_OK > /dev/ttyS0
              fi
              systemctl poweroff --no-block
            '';
          };
        })
      ];
    };
  first = makeGuest true;
  second = makeGuest false;
in
pkgs.runCommand "agent-guest-boot" { nativeBuildInputs = [ pkgs.coreutils ]; } ''
  export HOME="$TMPDIR"
  set -o pipefail
  mkdir nasa-journal
  cat > fixture.export <<'EOF'
  __REALTIME_TIMESTAMP=1794051000000000
  __MONOTONIC_TIMESTAMP=1
  _BOOT_ID=11111111111111111111111111111111
  _MACHINE_ID=22222222222222222222222222222222
  _SYSTEMD_UNIT=fixture.service
  MESSAGE=NASA_JOURNAL_FIXTURE

  EOF
  ${pkgs.systemd}/lib/systemd/systemd-journal-remote --output=nasa-journal/fixture.journal --split-mode=none fixture.export
  chmod 755 nasa-journal
  chmod 644 nasa-journal/fixture.journal
  for boot in FIRST SECOND; do
    case "$boot" in
      FIRST) runner=${first.config.microvm.declaredRunner} ;;
      SECOND) runner=${second.config.microvm.declaredRunner} ;;
    esac
    timeout 360 "$runner/bin/microvm-run" 2>&1 | tr -d '\r' | tee "$boot.log"
    grep -q "AGENT_TEST_''${boot}_BOOT_OK" "$boot.log" || { cat "$boot.log"; exit 1; }
  done
  mkdir -p "$out"
  cp FIRST.log SECOND.log "$out/"
''
