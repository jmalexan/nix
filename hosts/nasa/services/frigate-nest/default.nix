{ lib, pkgs, ... }:
let
  go2rtc = pkgs.callPackage ./package.nix { };
  python = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
  stateDir = "/var/lib/frigate-nest";
  relayConfig = "${stateDir}/go2rtc.yaml";
  frigateConfig = "/Data/smb/Internal/Services/frigate/config/config.yml";
in
{
  systemd.services.frigate-nest-seed = {
    description = "Copy the existing Nest source into private relay configuration";
    unitConfig.RequiresMountsFor = [ "/Data" ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "frigate-nest";
      StateDirectoryMode = "0700";
      ProtectSystem = "strict";
      ExecStart = "${python}/bin/python3 ${./seed.py} ${frigateConfig} ${relayConfig}";
    };
  };

  systemd.services.frigate-nest = {
    description = "Nest-only go2rtc RTSP relay for Frigate";
    wantedBy = [ "multi-user.target" ];
    requires = [
      "frigate-nest-seed.service"
      "docker.service"
    ];
    after = [
      "frigate-nest-seed.service"
      "docker.service"
    ];
    # Retry relay startup on deployment when the seeder itself is fixed.
    restartTriggers = [ ./seed.py ];
    # Collect evidence at the source without enabling credential-bearing debug logs.
    environment = {
      GO2RTC_NEST_DIAGNOSTICS = "1";
      GO2RTC_NEST_MEDIA_WATCHDOG = "1";
    };
    serviceConfig = {
      DynamicUser = true;
      LoadCredential = [ "go2rtc.yaml:${relayConfig}" ];
      ExecStart = "${lib.getExe go2rtc} -config %d/go2rtc.yaml";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  # Frigate reaches this over host.docker.internal. Only the Docker bridge
  # can reach RTSP; go2rtc's unauthenticated diagnostics API is loopback-only.
  networking.firewall.interfaces.docker0.allowedTCPPorts = [ 8556 ];
}
