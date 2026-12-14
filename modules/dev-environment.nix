# Cross-platform shared base for any host that has a human shell on it.
{ lib, pkgs, ... }:

{
  programs.fish.enable = true;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  nixpkgs.config.allowUnfree = true;

  environment.systemPackages =
    with pkgs;
    [
      git
      curl
      wget
      htop
      nano
      tree
    ]
    ++ lib.optionals stdenv.hostPlatform.isLinux [ bubblewrap ];
}
