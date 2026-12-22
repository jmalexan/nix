# Prefer SSH for new Rex connections. Keep direct Tailscale Serve as a fallback
# for paired clients and hosts that don't expose OpenSSH on their tailnet IP.
{ rex, vars, ... }:

{
  imports = [ rex.nixosModules.default ];

  # Rex's personal server uses a socket under /run/user/$UID. Keep that
  # runtime directory and the user manager alive after the last SSH logout.
  users.users.${vars.user.name}.linger = true;

  services.tailscale.enable = true;

  # Also installs the Rex executable on the system PATH for SSH logins.
  services.rex.loginServer = {
    enable = true;
    accounts.${vars.user.name}.principals = [ "tailscale:${vars.user.tailscaleLogin}" ];
    tailscaleServe = {
      enable = true;
      # Keep 443 available for the NAS's existing HTTPS services.
      httpsPort = 7297;
    };
  };
}
