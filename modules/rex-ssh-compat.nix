# Keep the NixOS Encrypt-then-MAC defaults first and add the SHA-256 MAC
# required by the Rex iOS SSH client.
{
  services.openssh.settings.Macs = [
    "hmac-sha2-512-etm@openssh.com"
    "hmac-sha2-256-etm@openssh.com"
    "umac-128-etm@openssh.com"
    "hmac-sha2-256"
  ];
}
