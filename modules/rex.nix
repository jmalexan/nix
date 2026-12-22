# OpenSSH starts Rex as the login user on a personal Unix socket.
{ rex, vars, ... }:

{
  imports = [
    rex.nixosModules.default
    (
      { config, lib, ... }:
      {
        # The upstream module only installs these when a system Rex server is on.
        # Keep them for personal servers without enabling a system listener.
        environment.systemPackages = [ config.services.rex.package ];
        programs.ssh.extraConfig = lib.mkAfter ''
          Include ${config.services.rex.package}/share/rex/ssh_config.d/50-rex.conf
        '';
      }
    )
  ];

  # Rex's personal server uses a socket under /run/user/$UID. Keep that
  # runtime directory and the user manager alive after the last SSH logout.
  users.users.${vars.user.name}.linger = true;

  services.tailscale.enable = true;
}
